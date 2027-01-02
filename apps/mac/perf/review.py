#!/usr/bin/env python3
"""The changes of a project on one page: every file below the other, a file or
one hunk staged, unstaged and undone where it is read, lines quoted in the
conversation; branches, and sending them. Isolated, with a fake agent and a
repository of its own; needs no front app. review.py [dark|light] [zh|en]"""
import pathlib, subprocess, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
login = lambda first, last: f"import {{ session }} from './session'\n\n{first}\n" + "".join(f"  step{n}()\n" for n in range(24)) + f"{last}\n"
with App(theme, language, files={"website/src/auth/login.ts": login("export function login() {", "}"), "website/README.md": "# site\n", "website/old-name.ts": "export {}\n", "website/dot.bin": "\0\1\2"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T; project = a.project
    def git(*args, at=None): return subprocess.run(["git", "-c", "user.name=T", "-c", "user.email=t@example.com", *args], cwd=at or project, capture_output=True, text=True, check=True).stdout
    remote = a.work / "remote.git"; remote.mkdir(); git("init", "-q", "--bare", "-b", "main", at=remote)
    git("init", "-qb", "main"); git("add", "."); git("commit", "-qm", "First version"); git("remote", "add", "origin", str(remote)); git("push", "-qu", "origin", "main"); git("switch", "-qc", "feature")
    (project / "src/auth/login.ts").write_text(login("export async function login() {", "}\n// the end"))
    (project / "README.md").write_text("# site\n\nmore\n"); (project / "added.ts").write_text("export const added = 1\n"); (project / "long.ts").write_text("".join(f"export const line{n} = {n}\n" for n in range(200))); (project / "dot.bin").write_bytes(b"\0\3\4"); git("mv", "old-name.ts", "new-name.ts")
    s = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": str(project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    names = lambda: a.buttons().split("\n"); staged = lambda: git("diff", "--cached"); draft = lambda: a.prefs().get("drafts", {}).get(s, {}).get("text", "")
    head = lambda path: T("Changes of ", "改动 ") + path; part = lambda verb, path, n: T(f"{verb[0]} hunk {n} of {path}", f"{verb[1]} {path} 第 {n} 块")
    stage, unstage, discard = ("Stage", "暂存"), ("Unstage", "取消暂存"), ("Discard", "还原")

    a.offers(T("Send", "发送")); a.press(T("Tools: files, search and git", "工具：文件、搜索与 Git")); a.press("Git"); a.press(T("Review the changes", "审查改动"))
    a.offers(head("src/auth/login.ts"), head("README.md"), head("added.ts"), head("dot.bin")); a.sees("export async function login() {", "// the end", "more", "export const added = 1", T("Binary file", "二进制文件")); a.shot("review")
    assert head("new-name.ts") not in names(), "a staged rename is not among what is not staged"; a.ok("every change on one page")

    # Two pages down, inside a long file: its name has stayed at the top, the others are gone.
    a.press("~" + T("Changes", "改动")); [a.run("key", a.app.pid, 121, "") for _ in range(2)]; a.until(lambda: head("long.ts") in names() and head("README.md") not in names() and "line40 " in a.texts(), "the name of the file that is read stays")
    a.shot("review-pinned"); [a.run("key", a.app.pid, 116, "") for _ in range(3)]; a.offers(head("README.md")); a.ok("the name of a long file stays in view")

    a.press(part(stage, "src/auth/login.ts", 1)); a.until(lambda: "+export async function login() {" in staged() and "the end" not in staged(), "one hunk staged")
    a.until(lambda: part(stage, "src/auth/login.ts", 2) not in names() and "import { session }" not in a.texts(), "what is staged has left the page")
    a.press(T("Changes that are staged", "已暂存的改动")); a.offers(head("src/auth/login.ts"), head("new-name.ts")); a.sees("export async function login() {", "rename from old-name.ts"); a.shot("review-staged")
    a.press(part(unstage, "src/auth/login.ts", 1)); a.until(lambda: "login.ts" not in staged(), "the hunk unstaged"); a.until(lambda: head("src/auth/login.ts") not in names(), "and gone from what is staged")
    a.press(T("Changes that are not staged", "未暂存的改动")); a.offers(part(stage, "src/auth/login.ts", 2)); a.ok("a hunk is staged and unstaged")

    a.press(part(discard, "src/auth/login.ts", 2)); a.press(T("Discard", "还原")); a.until(lambda: (project / "src/auth/login.ts").read_text() == login("export async function login() {", "}"), "one hunk undone")
    a.until(lambda: "// the end" not in a.texts(), "and gone from the page"); assert part(discard, "added.ts", 1) not in names() and T("Discard changes of ", "还原文件 ") + "added.ts" not in names(), "a file git does not know is not discarded"; a.ok("a hunk is undone")

    a.press(head("README.md")); a.until(lambda: "more" not in a.texts(), "a folded file"); a.shot("review-folded"); a.press(head("README.md")); a.sees("more")
    a.press(T("Stage file ", "暂存文件 ") + "README.md"); a.until(lambda: "README.md" in git("diff", "--cached", "--name-only"), "a whole file staged"); a.until(lambda: head("README.md") not in names(), "and gone"); a.ok("files fold and are staged whole")

    a.press("+export async function login() {"); a.press(T("Quote in the conversation", "引用到对话"))
    a.until(lambda: draft().startswith("`src/auth/login.ts:1-") and "```diff\n" in draft() and "+export async function login() {" in draft() and "added" not in draft(), "the lines of one file, with where they are")
    a.shot("review-quote"); a.press(":" + T("Message", "消息") + "="); a.ok("lines are quoted in the conversation")

    a.press(T("Changes since the branch began", "分支开始以来的改动")); a.offers(head("src/auth/login.ts"), head("README.md"), head("new-name.ts")); a.sees("origin/main"); assert part(stage, "src/auth/login.ts", 1) not in names(), "a branch is read, not staged"
    a.shot("review-branch"); a.ok("what the branch did")

    # The list of git: the branch is sent, and another one is gone to.
    a.press(T("Back to changes", "返回变更")) if T("Back to changes", "返回变更") in names() else None
    a.offers(T("Push", "推送")); a.press(T("Push", "推送")); a.until(lambda: "feature" in git("branch", "--list", at=remote), "the branch is at the remote", 30)
    a.until(lambda: git("rev-parse", "--abbrev-ref", "feature@{u}").strip() == "origin/feature", "and tracked"); a.ok("a branch is sent")
    a.choose(T("Branch ", "分支 ") + "feature", "%main"); a.until(lambda: git("symbolic-ref", "--short", "HEAD").strip() == "main", "another branch"); a.offers(T("Branch ", "分支 ") + "main"); a.shot("review-git"); a.ok("another branch")
    print("all", len(a.done), "passed")
