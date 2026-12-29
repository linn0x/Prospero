#!/usr/bin/env python3
"""New Session: what is missing is said, a form put aside goes on, terminals keep
their own approval, a session is made like another; and lines that resize.
Isolated, with a fake agent; needs no front app. form.py [dark|light] [zh|en]"""
import pathlib, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/hello.txt": "hello\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}, prefs={"projects": []}) as a:
    T = a.T; root = str(a.project); new = T("New Session", "新建会话"); accounts = T("Set Up Accounts…", "管理账号…"); create = T("Create Session", "创建会话")
    a.press(new); a.offers(T("Add Your First Workspace…", "添加第一个工作区…")); a.sees(T("Choose a workspace first.", "请先选择工作区。")); a.shot("first"); a.press(T("Cancel", "取消")); a.ok("no workspace yet")

    chat = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": root, "approvalPolicy": "strict", "autoApprove": False})["id"]
    a.offers(T("Send", "发送")); time.sleep(.5)
    a.press(new); a.offers(accounts); a.choose("Agent", "%Codex" + T(" (not found)", "（未找到）"))
    a.sees(T("Install Codex or add it to this Mac’s PATH.", "这台 Mac 找不到 Codex，请先安装或将它加入 PATH。"))
    a.offers(T("Check Again", "重新检查")); a.shot("missing"); a.ok("missing agent")
    a.choose("Agent", "%Grok" + T(" (not found)", "（未找到）")); a.sees(T("This agent asks as its own configuration says.", "此终端的操作确认由 CLI 自身的配置决定。")); a.shot("grok")
    a.choose("Agent", "%Claude"); a.choose(T("Session type", "会话类型"), "%" + T("Agent TUI · Terminal", "终端 (Agent TUI)")); a.choose(T("Approval", "操作确认"), "%" + T("Strict", "严格")); a.sees(T("Uses the CLI’s default approval mode.", "使用 CLI 默认的操作确认模式。")); a.shot("form")
    a.press(accounts); a.sees(T("Your new session is waiting.", "新建会话还没完成。")); a.shot("waiting"); a.press(T("Continue", "继续创建")); a.offers(create)
    a.until(lambda: T("Uses the CLI’s default approval mode.", "使用 CLI 默认的操作确认模式。") in a.texts(), "the approval chosen before"); a.ok("a form put aside")
    a.press(create); a.until(lambda: any(s["kind"] == "pty" and s["approvalPolicy"] == "strict" for s in a.call("/v1/sessions?limit=9")["items"]), "a strict terminal", 30)
    a.until(lambda: a.prefs().get("newSessionTerminalPolicy") == "strict" and not a.prefs().get("newSessionPolicy"), "terminals keep their own approval"); a.ok("approval of terminals")

    before = {s["id"] for s in a.call("/v1/sessions?limit=9")["items"]}
    def copy(): a.run("press", a.app.pid, "!Login chat|" + T("Menu", "菜单")); time.sleep(.5); return a.run("press", a.app.pid, "%" + T("New Session with These Settings", "按此配置新建会话")).returncode == 0
    a.until(copy, "a session made like this one"); a.until(lambda: any(s["id"] not in before and s["approvalPolicy"] == "strict" and s["title"] == T("Login chat Copy", "Login chat 副本") for s in a.call("/v1/sessions?limit=9")["items"]), "the copy", 30); a.ok("a session like another")

    a.press("^" + T("Resize the sidebar", "调整侧栏宽度")); a.until(lambda: a.prefs()["sidebarWidth"] == 250, "a wider sidebar")
    for _ in range(6): a.press("^-" + T("Resize the sidebar", "调整侧栏宽度"))
    a.until(lambda: a.prefs()["sidebarWidth"] == 200, "not narrower than it may be")
    a.press(T("Tools: files, search and git", "工具：文件、搜索与 Git")); a.press("^-" + T("Resize the tools", "调整工具面板宽度")); a.until(lambda: a.prefs()["toolsWidth"] == 580, "wider tools"); a.ok("lines that resize")
    print("all", len(a.done), "passed")
