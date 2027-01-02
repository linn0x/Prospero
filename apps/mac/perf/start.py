#!/usr/bin/env python3
"""Beginning a session, without a form: what is missing is said, what was chosen
waits while an account is set up, terminals keep their own approval, what is
written is the first message; a session is made like another; and lines that
resize. Isolated, with a fake agent; needs no front app. start.py [dark|light] [zh|en]"""
import pathlib, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/hello.txt": "hello\n", "website/src/login.ts": "\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}, prefs={"projects": []}) as a:
    T = a.T; root = str(a.project); new = T("New Session", "新建会话"); send = T("Send", "发送"); field = T("Message", "消息"); options = T("Options", "选项"); place = T("Workspace", "工作区")
    model = T("Default Model", "默认模型"); missing = T(" (not found)", "（未找到）"); tui = lambda name: T(f"Return opens {name} in a terminal", f"回车在终端里打开 {name}")
    sessions = lambda: a.call("/v1/sessions?limit=20")["items"]; names = lambda: a.buttons().split("\n")
    def write(text, enter=False): a.press("~" + field); a.run("type", a.app.pid, text, *([] if enter else ["-"])); time.sleep(.2)
    # A button that is not enabled answers a press and does nothing.
    def refused(why): a.run("press", a.app.pid, send); time.sleep(.6); assert len(sessions()) == made[0], why
    made = [0]; a.offers(place, send); write("hello"); refused("nothing begins without a workspace"); a.press(f":{field}="); a.shot("first"); a.ok("no workspace yet")

    chat = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": root, "approvalPolicy": "strict", "autoApprove": False})["id"]
    a.until(lambda: place not in names(), "the session that was made is shown"); time.sleep(.5)
    a.press(new); a.offers(place, "Agent", model, options); assert not [s for s in sessions() if s["id"] != chat], "asking for a session makes none"; a.shot("start")
    a.run("key", a.app.pid, 53, ""); a.until(lambda: place not in names(), "Escape goes back to the tab"); a.press(new); a.offers(place); a.ok("the page where a session begins")

    a.choose("Agent", "%Codex" + missing); a.sees(T("Install Codex or add it to this Mac’s PATH.", "这台 Mac 找不到 Codex，请先安装或将它加入 PATH。"))
    made[0] = 1; write("hello"); refused("a missing agent begins nothing"); a.press(f":{field}="); a.shot("missing"); a.ok("missing agent")
    a.choose("Agent", "%Grok" + missing); a.sees(tui("Grok")); assert options not in names(), "Grok asks as it is set up to"; a.shot("grok")
    a.choose("Agent", "%Claude"); a.choose("Agent", "%" + T("Agent TUI · Terminal", "终端 (Agent TUI)")); a.sees(tui("Claude")); a.choose(options, "%" + T("Strict", "严格")); a.shot("terminal")
    a.choose(model, "%" + T("Set Up Accounts…", "管理账号…")); a.sees(T("Your new session is waiting.", "新建会话还没完成。")); a.shot("waiting"); a.press(T("Continue", "继续创建")); a.sees(tui("Claude")); a.ok("what was chosen waits")
    a.press(send); a.until(lambda: any(s["kind"] == "pty" and s["approvalPolicy"] == "strict" for s in sessions()), "a strict terminal", 30)
    a.until(lambda: a.prefs().get("newSessionTerminalPolicy") == "strict" and not a.prefs().get("newSessionPolicy"), "terminals keep their own approval"); a.until(lambda: place not in names(), "the terminal is shown"); a.ok("approval of terminals")

    a.press(new); a.sees(tui("Claude")); a.choose("Agent", "%" + T("Conversation", "对话")); a.offers(options); a.gone(tui("Claude"))
    write("look at @log"); a.offers("@login.ts"); a.shot("files"); a.run("key", a.app.pid, 36, ""); a.sees("look at @src/login.ts "); assert len(sessions()) == 2, "Return chose the file and began nothing"
    write("and say hello", enter=True); told = lambda: next(s for s in sessions() if s["kind"] == "structured" and s["id"] != chat)
    a.until(lambda: told()["approvalPolicy"] == "standard" and told()["workspace"] == root, "a conversation", 30); a.sees("echo look at @src/login.ts and say hello", seconds=20); a.until(lambda: place not in names(), "it is shown")
    a.until(lambda: a.call("/v1/sessions/" + told()["id"])["status"] not in ("running", "starting"), "idle", 20); a.shot("begun"); print("     title:", told()["title"])
    a.until(lambda: a.prefs().get("newSessionKinds", {}).get("claude") == "structured" and a.prefs().get("newSessionPolicy") == "standard", "what was chosen is kept"); a.ok("what is written is the first message")

    before = {s["id"] for s in sessions()}
    def copy(): a.run("press", a.app.pid, "!Login chat|" + T("Menu", "菜单")); time.sleep(.5); return a.run("press", a.app.pid, "%" + T("New Session with These Settings", "按此配置新建会话")).returncode == 0
    a.until(copy, "a session made like this one"); a.until(lambda: any(s["id"] not in before and s["approvalPolicy"] == "strict" and s["title"] == T("Login chat Copy", "Login chat 副本") for s in sessions()), "the copy", 30); a.ok("a session like another")

    a.press("^" + T("Resize the sidebar", "调整侧栏宽度")); a.until(lambda: a.prefs()["sidebarWidth"] == 250, "a wider sidebar")
    for _ in range(6): a.press("^-" + T("Resize the sidebar", "调整侧栏宽度"))
    a.until(lambda: a.prefs()["sidebarWidth"] == 200, "not narrower than it may be")
    a.press(T("Tools: files, search and git", "工具：文件、搜索与 Git")); a.press("^-" + T("Resize the tools", "调整工具面板宽度")); a.until(lambda: a.prefs()["toolsWidth"] == 580, "wider tools"); a.ok("lines that resize")
    print("all", len(a.done), "passed")
