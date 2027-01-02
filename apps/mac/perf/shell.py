#!/usr/bin/env python3
"""The frame of the window: start screen, tabs, sidebar, focus mode, history.
Isolated, with a fake agent. shell.py [dark|light] [zh|en]"""
import pathlib, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/hello.txt": "hello\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T; root = str(a.project)
    tabs = lambda: [t["focused"] for g in (a.prefs().get("windows") or [{"groups": {}}])[0]["groups"].values() for t in g["tabs"]]
    chats = [a.call("/v1/agent-sessions", {"agent": "claude", "title": f"Chat {n}", "workspace": root, "approvalPolicy": "strict", "autoApprove": False})["id"] for n in range(16)]
    a.until(lambda: len(tabs()) == 16, "a tab for each")
    a.choose(T("All tabs", "全部标签"), "%Chat 12"); a.until(lambda: a.prefs()["windows"][0]["groups"][root]["tabs"][12]["id"] == a.prefs()["windows"][0]["groups"][root]["selected"], "the chosen tab is in front"); a.shot("tabs"); a.ok("all tabs in a menu")
    a.command(T("Move Tab Left", "标签左移")); a.until(lambda: tabs()[11] == chats[12], "one place to the left"); a.ok("move a tab")

    more = T("Show 10 more", "再显示 10 个"); fewer = T("Show fewer", "收起"); act = "|" + T("Open", "打开")
    a.press("!" + more + act); a.sees(fewer); a.press("!" + fewer + act); a.sees(more); a.ok("a shorter list again")

    a.command(T("Focus Mode", "专注模式")); leave = T("Exit Focus Mode (⌥⌘F)", "退出专注模式 (⌥⌘F)"); a.offers(leave); a.until(lambda: a.prefs()["focusMode"], "focus mode is kept"); a.shot("focus")
    a.press(leave); a.until(lambda: not a.prefs()["focusMode"], "and ends"); a.ok("focus mode")

    a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(T("Appearance", "外观")); time.sleep(.4); a.run("key", a.app.pid, 125, ""); a.sees(T("Applies to every open terminal", "立即应用到所有打开的终端")); a.run("key", a.app.pid, 119, ""); a.sees("PID "); a.run("key", a.app.pid, 126, ""); time.sleep(.3); a.run("key", a.app.pid, 115, ""); a.sees(T("Open at login", "开机启动"))
    # Back goes through the six pages just seen.
    for _ in range(6): assert T("Send", "发送") not in a.buttons().split("\n"); a.command(T("Previous Session", "返回上一个会话"))
    a.offers(T("Send", "发送")); a.ok("arrow keys in the settings")

    back = T("Previous Session", "返回上一个会话")
    a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(T("Accounts", "账号")); a.press(T("Phones", "手机")); a.command(back); a.until(lambda: "windows" in a.prefs() and T("sign-in", "账号") in a.texts(), "the accounts again"); a.shot("back")
    a.command(back); a.command(back); a.offers(T("Send", "发送")); a.ok("settings are in the history")

    for _ in range(16): a.command(T("Close", "关闭"))
    a.offers(T("Workspace", "工作区"), T("Send", "发送")); a.shot("start"); a.press("Chat 15, website, " + T("Idle", "空闲")); a.until(lambda: tabs() == [chats[15]], "the session from the start screen"); a.ok("start screen")

    a.call("/v1/terminals", {"title": "Keys", "agent": "shell", "workspace": root, "size": {"cols": 80, "rows": 24}}); out = a.project / "keys.txt"
    a.press("Keys, " + T("Running", "运行中")); a.until(lambda: "website %" in a.texts(), "a prompt", 20); key = lambda code, mods="": (a.run("key", a.app.pid, code, mods), time.sleep(.1))
    # Figures only: letters would go to an input method, if the user has one on.
    def figures(text): [a.run("key", a.app.pid, {"1": 18, "2": 19, "3": 20, " ": 49}[c], "") for c in text]; time.sleep(.2)
    a.press("~Terminal"); figures("111"); key(123, "c"); figures("2 "); key(124, "c"); figures("333"); a.sees("% 2 111333")
    key(123, "o"); key(117, "c"); a.gone("111333"); a.sees("% 2"); key(51, "c"); a.gone("% 2"); a.ok("editing the line of a terminal")
    print("all", len(a.done), "passed")
