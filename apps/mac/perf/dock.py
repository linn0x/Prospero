#!/usr/bin/env python3
"""The tools beside a session: files of a project that has no session yet, the
terminal, details, and child sessions. Isolated, with a fake agent. dock.py [dark|light] [zh|en]"""
import pathlib, subprocess, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/hello.txt": "hello from disk\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T; root = str(a.project); shells = lambda: [s for s in a.call("/v1/sessions?limit=50")["items"] if s["agent"] == "shell"]
    subprocess.run(["git", "init", "-q", root], check=True)
    a.press(T("Tools: files, search and git", "工具：文件、搜索与 Git")); a.offers("hello.txt"); a.press("hello.txt"); a.sees("hello from disk"); assert not a.call("/v1/sessions?limit=5")["items"]; a.ok("files without a session")

    more = T("Open a tool", "打开工具标签"); a.choose(more, "%" + T("Terminal", "终端")); a.until(lambda: len(shells()) == 1, "a terminal"); a.type("echo dock-$((40+2)) > out.txt"); a.until(lambda: (a.project / "out.txt").read_text() == "dock-42\n", "typed into the terminal"); a.shot("terminal"); a.ok("terminal")
    first = shells()[0]["id"]; a.press(T("Close Terminal", "关闭 终端")); a.choose(more, "%" + T("Terminal", "终端")); a.type("echo again > out.txt"); a.until(lambda: (a.project / "out.txt").read_text() == "again\n", "the same terminal"); assert [s["id"] for s in shells()] == [first]; a.ok("closing a tab keeps the terminal")

    chat = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": root, "approvalPolicy": "strict", "autoApprove": False})["id"]
    a.sees(T("Say what you want", "说说你想做什么")); a.choose(more, T("Details", "详情")); a.sees("Claude", chat, T("Strict", "严格")); a.shot("details"); a.ok("details")

    a.choose(T("Options", "选项"), T("Start a Child Session…", "派发子会话…"))
    a.sees(T("Start a Child Session", "派发子会话")); a.fill(T("Task", "任务"), "short please", enter=False); a.press(T("Open it now", "派发后打开")); a.shot("child-form"); a.press(T("Start", "派发"))
    a.until(lambda: len(a.call(f"/v1/agent-sessions/{chat}/cross-model-children")["items"]) == 1, "a child session", 30); child = a.call(f"/v1/agent-sessions/{chat}/cross-model-children")["items"][0]["sessionId"]
    a.offers(T("Open Session", "打开子会话"), seconds=20); a.sees(T("Child session · done", "子会话 · 已完成"), T("News of the child sessions", "子会话的进展"), "short please"); a.shot("child-card"); a.press(T("Open Session", "打开子会话")); a.sees(child, "short please"); a.ok("child session")
    # Closing the tools gives the keyboard back, also after its list lost the focused row.
    (a.project / "gone.txt").write_text("bye"); out = a.work / "typed"
    a.call("/v1/terminals", {"title": "keys", "agent": "custom", "workspace": str(a.project), "size": {"cols": 80, "rows": 24}, "command": f"while read x; do echo \"$x\" >> {out}; done"})
    a.press("!keys|" + T("Open", "打开")); time.sleep(.8)
    if T("Hide tools", "隐藏工具") not in a.buttons().split("\n"): a.press(T("Tools: files, search and git", "工具：文件、搜索与 Git"))
    a.press(T("Files", "文件")); a.press(T("Refresh project", "刷新项目")); a.offers("gone.txt"); a.press("!gone.txt|" + T("Move to Trash", "移入回收站")); time.sleep(.5); a.press(T("Move to Trash", "移入回收站"))
    a.until(lambda: (a.work / "trash/gone.txt").exists(), "the trash"); a.press(T("Hide tools", "隐藏工具")); time.sleep(.5); a.run("key", a.app.pid, 23, ""); a.run("key", a.app.pid, 36, "")
    a.until(lambda: out.read_text() == "5\n", "the terminal has the keyboard"); a.ok("the keyboard after the tools")
    print("all", len(a.done), "passed")
