#!/usr/bin/env python3
"""The tools beside a session: files, editor, search, git and diffs, with real
keys on a real repository. Isolated data, clipboard and Trash. tools.py [dark|light] [zh|en] [inside]
With "inside" a bench build (BENCH=1 scripts/build-app.sh) drives itself; that needs no screen."""
import json, os, pathlib, shutil, signal, subprocess, sys, tempfile, time, urllib.request, zlib, struct
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
inside = "inside" in sys.argv; words = [a for a in sys.argv[1:] if a != "inside"]; theme, language = (words + ["dark", "zh"][len(words):])[:2]; T = lambda en, zh: zh if language == "zh" else en
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"; board = "prospero-test-" + work.name
shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
if shots: shots.mkdir(parents=True, exist_ok=True)
for tool in ("key", "press", "board", "pointer"):
    out = mac / f".build/{tool}"
    if not out.exists() or out.stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(out)], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text()); r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def front(): return subprocess.run(["lsappinfo", "info", "-only", "name", subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()], capture_output=True, text=True).stdout.strip()
def until(test, what, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if test(): return
        except (OSError, ValueError, KeyError, IndexError, StopIteration): pass
        time.sleep(.05)
    shot("failed"); raise SystemExit(f"--- texts\n{texts()[-1500:]}\n--- buttons\n{buttons()[-1500:]}\n--- log\n{(work / 'app.log').read_text()[-500:]}\nFRONT {front()}\nFAIL {what}")
def run(tool, *args): return subprocess.run([str(mac / f".build/{tool}"), *map(str, args)], capture_output=True, text=True)
def key(code, mods=""):
    # Shortcuts reach only the front app.
    if "c" in mods:
        front = subprocess.run("lsappinfo info -only pid $(lsappinfo front)", shell=True, capture_output=True, text=True).stdout
        if f"={app.pid}" not in front.replace(" ", ""): raise SystemExit("INTERRUPTED: another program is in front; run this again on an idle Mac")
    run("key", app.pid, code, mods); time.sleep(.1)
def press(title): until(lambda: run("press", app.pid, title).returncode == 0, f"press {title!r}"); time.sleep(.1)
def texts(): return run("press", app.pid, "=").stdout
def buttons(): return run("press", app.pid, "-").stdout
def shown(name): return name in buttons().split("\n")
def shot(name):
    if shots: time.sleep(.5); w = [l.split() for l in run("pointer", app.pid, "windows").stdout.split("\n") if l][0][0]; subprocess.run(["screencapture", "-x", "-o", "-l", w, str(shots / f"{name}.png")])
def paste(text): run("board", board, text); key(9, "c")
# Plain fields read the user's own clipboard, so they get digits; "/" is the one of the keypad, which input methods leave alone.
def digits(text): [key({"1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29, "/": 75}[c]) for c in text]
def git(*args): return subprocess.run(["git", "-c", "user.name=T", "-c", "user.email=t@example.com", *args], cwd=project, capture_output=True, text=True, check=True).stdout
done = []
def ok(name): done.append(name); print("ok  ", name, flush=True)
def png():
    rows = b"".join(b"\0" + bytes([40 + x, 90 + y, 200]) * 1 for y in range(1) for x in range(1)); part = lambda k, d: struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
    return b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b"")

project = work / "website"; (project / "src/auth").mkdir(parents=True); (work / "desktop").mkdir(); (work / "trash").mkdir()
login = "import { session } from './session'\n\nexport async function login(name: string) {\n  const user = await find(name) // look it up\n  session.user = user\n  redirect('/home')\n}\n"
files = {"src/auth/login.ts": login, "src/session.ts": "export const session = { user: null }\n", "README.md": "# Website\n\nA **small** site. See [login](src/auth/login.ts#L5).\n\n- one\n- two\n",
    "src/long.ts": "".join(f"export const value{n} = {n}\n" for n in range(1, 901)), "1111.txt": "quick\n", "crlf.txt": "a\r\nb\r\n", "old-name.ts": "".join(f"line {n}\n" for n in range(9)), "gone.txt": "bye\n"}
for name, text in files.items(): (project / name).write_bytes(text.encode())
(project / "gbk.txt").write_bytes("你好".encode("gbk")); (project / "data.bin").write_bytes(b"\0\1\2"); (project / "dot.png").write_bytes(png())
git("init", "-qb", "main"); git("config", "user.name", "T"); git("config", "user.email", "t@example.com"); git("add", "."); git("commit", "-qm", "First version")
(project / "src/auth/login.ts").write_text(login.replace("  redirect('/home')\n", "  await session.save()\n  redirect(target ?? '/home')\n").replace("find(name)", "findUser(name)"))
git("mv", "old-name.ts", "new-name.ts"); (project / "added.ts").write_text("export {}\n")
(work / "desktop/native.json").write_text(json.dumps({"theme": theme, "language": language, "projects": [str(project)]}))
prefs = lambda: json.loads((work / "desktop/native.json").read_text())
app = subprocess.Popen([str(mac / (".build/bench" if inside else ".build") / "ProsperoDev.app/Contents/MacOS/Prospero"), "-NSWindow Frame main", "60 80 1380 800 0 0 1470 923"], stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT,
    env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_APP_DAEMON=binary, PROSPERO_PASTEBOARD=board, PROSPERO_TRASH=str(work / "trash"), **({"PROSPERO_TOOLS_BENCH": str(shots or work)} if inside else {})))
try:
    until(lambda: call("/v1/health")["status"], "daemon")
    def session(title): return call("/v1/terminals", {"title": title, "agent": "custom", "workspace": str(project), "size": {"cols": 80, "rows": 24}, "command": f"echo ready {title}; while read x; do echo \"$x\" >> {work}/typed-{title}; done"})["id"]
    a, b = session("111"), session("222"); until(lambda: "111" in buttons(), "sessions") if not inside else None
    if inside:
        code = app.wait(90); print((work / "app.log").read_text(), end=""); assert (work / "trash/notes/a.md").exists() or code; raise SystemExit(code)
    time.sleep(.6)
    def typed(name): return (work / f"typed-{name}").read_text() if (work / f"typed-{name}").exists() else ""
    key(35, "cs"); time.sleep(.3); [key(18) for _ in range(3)]; key(36); time.sleep(.6)
    key(18); key(36); until(lambda: typed("111") == "1\n", "the terminal has the keyboard")

    press(T("Tools: files, search and git", "工具：文件、搜索与 Git")); until(lambda: shown("README.md") and shown("src"), "the tree"); assert ".git" not in buttons().split("\n")
    key(19); key(36); until(lambda: typed("111") == "1\n2\n", "opening the tools leaves the keyboard alone"); shot("files")
    press(T("Expand tools", "展开工具面板")); time.sleep(.3)  # lists stay beside the file
    press("src"); press("auth"); press("login.ts"); until(lambda: "findUser(name)" in texts(), "the file"); shot("editor"); ok("tree and file")

    login_file = project / "src/auth/login.ts"; before = login_file.read_bytes()
    assert run("press", app.pid, "+findUser(name)").returncode == 0; key(126, "c"); paste("// 1\n"); until(lambda: "// 1\n" in texts() and T("Unsaved changes", "尚未保存") in texts(), "an edit"); assert login_file.read_bytes() == before
    key(1, "c"); until(lambda: login_file.read_bytes() == b"// 1\n" + before and T("Saved", "已保存") in texts(), "⌘S"); ok("edit and save")
    key(6, "c"); until(lambda: T("Unsaved changes", "尚未保存") in texts(), "undo after saving"); login_file.write_bytes(b"// disk\n" + before); press(T("Refresh project", "刷新项目"))
    until(lambda: T("File changed on disk", "文件已在磁盘更新") in texts(), "the notice"); shot("conflict"); key(1, "c"); time.sleep(.5); assert login_file.read_bytes().startswith(b"// disk"), "a save over a newer file"
    press(T("Keep mine", "保留修改")); time.sleep(.4); assert run("press", app.pid, "+findUser(name)").returncode == 0; key(1, "c"); until(lambda: login_file.read_bytes() == before, "my version, exactly"); ok("someone else changed the file")
    login_file.write_bytes(b"// two\n" + before); press(T("Refresh project", "刷新项目")); until(lambda: "// two" in texts(), "an unedited file follows the disk"); login_file.write_bytes(before); press(T("Refresh project", "刷新项目")); until(lambda: "// two" not in texts(), "and back"); ok("reading again")

    # Terminal output and other sessions do not take the keyboard from the file.
    run("press", app.pid, "+findUser(name)"); key(126, "c"); session("333"); time.sleep(.8); paste("// kept\n"); until(lambda: "// kept" in texts(), "still typing in the file")
    key(35, "cs"); time.sleep(.3); [key(19) for _ in range(3)]; key(36); time.sleep(.6); key(20); key(36); until(lambda: typed("222") == "3\n", "another session gets the keyboard")
    key(35, "cs"); time.sleep(.3); [key(18) for _ in range(3)]; key(36); time.sleep(.6); until(lambda: "// kept" in texts(), "edits survive switching sessions"); key(21); key(36); until(lambda: typed("111").endswith("4\n"), "back in the terminal"); ok("focus and sessions")
    key(12, "c"); until(lambda: T("files have unsaved changes", "个文件尚未保存") in texts(), "quitting asks"); assert "src/auth/login.ts" in texts(); press(T("Cancel", "取消")); time.sleep(.3); assert app.poll() is None
    press(T("Close ", "关闭 ") + "login.ts"); until(lambda: T("Your changes are lost", "修改将会丢失") in texts(), "closing asks"); shot("unsaved"); press(T("Discard Changes", "放弃修改")); until(lambda: "// kept" not in texts() and not shown("login.ts, " + T("unsaved", "未保存")), "closed"); assert login_file.read_bytes() == before; ok("unsaved work is never dropped silently")

    press("crlf.txt"); until(lambda: "a\r\nb\r\n" in texts() or "crlf" in buttons(), "crlf"); until(lambda: run("press", app.pid, "+a\r\nb").returncode == 0, "select"); key(126, "c"); key(18); key(36); key(1, "c"); until(lambda: (project / "crlf.txt").read_bytes() == b"1\r\na\r\nb\r\n", "Return follows the file"); ok("line ends")
    press("gbk.txt"); until(lambda: T("not UTF-8", "不是 UTF-8") in texts(), "gbk"); press("data.bin"); until(lambda: T("Binary file", "二进制文件") in texts(), "binary"); press("dot.png"); time.sleep(.4); press("README.md"); until(lambda: "small" in texts() and "**small**" not in texts(), "markdown is shown as it reads"); shot("markdown"); press(T("Editor", "编辑器")); until(lambda: "**small**" in texts(), "its source"); ok("other kinds of files")

    key(3, "cs"); time.sleep(.3); digits("777"); until(lambda: T("1 results in 1 files", "1 条结果 · 1 个文件") in texts(), "search"); shot("search"); press("export const value777 = 777"); until(lambda: T("Ln 777, Col 1", "行 777, 列 1") in texts(), "the line of the result"); shot("result"); ok("search")
    key(35, "c"); time.sleep(.4); [key(18) for _ in range(4)]; time.sleep(.2); shot("quick-open"); key(36); until(lambda: "quick\n" in texts(), "quick open"); time.sleep(.3); key(26); until(lambda: "7quick" in texts() or "quick\n7" in texts(), "typing in the file at once"); key(6, "c"); time.sleep(.3); key(13, "c"); until(lambda: not shown("1111.txt, x") and "quick\n" not in texts(), "⌘W closes the file"); ok("quick open")

    press("Git"); until(lambda: shown("login.ts, src/auth, M") and shown("added.ts, U") and shown("new-name.ts, R"), "changes"); press("login.ts, src/auth, M"); until(lambda: "await session.save()" in texts() and "redirect('/home')" in texts(), "both sides"); shot("diff")
    until(lambda: "find(name) // look it up\n  const user = await findUser(name)" in texts(), "one column when narrow")  # two columns: tools.py inside
    press("!login.ts, src/auth|" + T("Stage ", "暂存 ") + "src/auth/login.ts"); until(lambda: git("diff", "--cached", "--name-only").count("login.ts") == 1, "staged"); press("!login.ts, src/auth|" + T("Unstage ", "取消暂存 ") + "src/auth/login.ts"); until(lambda: "login.ts" not in git("diff", "--cached", "--name-only"), "unstaged")
    press("!" + T("Changes", "工作区变更") + "|" + T("Stage all", "暂存全部")); until(lambda: git("diff", "--name-only") == "" and "added.ts" in git("diff", "--cached", "--name-only"), "all staged"); until(lambda: T("Working tree clean", "工作区干净") in texts(), "clean")
    assert run("press", app.pid, "~" + T("Commit message", "提交说明")).returncode == 0; paste("Save the session first"); time.sleep(.3); shot("git"); press(T("Commit staged changes", "提交已暂存的更改")); until(lambda: git("log", "-1", "--format=%s") == "Save the session first\n" and T("Commit created", "提交成功") in texts(), "commit"); until(lambda: "Save the session first" in texts(), "history"); ok("git")

    press(T("Files", "文件")); press(T("New file", "新建文件")); time.sleep(.4); digits("88"); key(36); until(lambda: (project / "88").exists() and shown("88"), "new file"); press(T("New folder", "新建文件夹")); time.sleep(.4); digits("5/5"); key(36); until(lambda: T("Enter a valid", "请输入有效") in texts(), "a bad name"); key(36); assert not (project / "5").exists()
    time.sleep(.5); press(T("New folder", "新建文件夹")); time.sleep(.4); digits("99"); key(36); until(lambda: (project / "99").is_dir() and shown("99"), "new folder"); ok("new files and folders")
    press("!gone.txt|" + T("Rename", "重命名")); time.sleep(.5); key(0, "c"); digits("66"); key(36); until(lambda: (project / "66").exists() and shown("66"), "rename")
    press("!66|" + T("Move to Trash", "移入回收站")); time.sleep(.5); press(T("Move to Trash", "移入回收站")); until(lambda: (work / "trash/66").exists() and not shown("66"), "trash"); ok("rename and trash")

    until(lambda: any(d["visible"] for d in prefs()["docks"].values()), "remembered"); press(T("Hide tools", "隐藏工具")); until(lambda: not shown("README.md"), "hidden"); time.sleep(.3); key(23); key(36); until(lambda: typed("111").endswith("5\n"), "the terminal has the keyboard again"); ok("hide")
    print("all", len(done), "passed")
finally:
    app.terminate()
    try: app.wait(5)
    except subprocess.TimeoutExpired: app.kill()
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    if shots and (work / "app.log").exists(): shutil.copy(work / "app.log", shots / "app.log")
    shutil.rmtree(work, ignore_errors=True)
