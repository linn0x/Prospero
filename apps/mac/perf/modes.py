#!/usr/bin/env python3
"""The sidebar's two modes: coding lists the workspaces, the assistant only the Bots.
modes.py [dark|light] [zh|en]"""
import sys
from ui import App
from botwork import bot
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
with App(theme, language) as a:
    T = a.T; name = next(b for b in bot(a, kind="list")["bots"] if b["id"] == "master")["name"]
    a.offers(T("New Session", "新建会话")); a.sees("website"); assert name not in a.texts() and "Bots" not in a.texts(), "no Bots among the workspaces"; a.shot("coding"); a.ok("coding")
    a.press(T("Assistant", "助理")); a.sees(name); a.offers(T("New Bot", "新建 Bot")); a.gone("website"); a.until(lambda: a.prefs().get("assistantMode") is True, "the mode is kept"); a.shot("assistant"); a.ok("assistant")
    a.press("!" + name + "|" + T("Open", "打开")); a.offers(T("Chat", "对话"), T("Memory", "记忆")); a.shot("bot"); a.ok("opens a Bot")
    a.press(T("Coding", "编码")); a.sees("website"); a.until(lambda: a.prefs().get("assistantMode") is False, "the mode is kept"); a.shot("back"); a.ok("back")
