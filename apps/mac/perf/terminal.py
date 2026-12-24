#!/usr/bin/env python3
"""Terminals: who types, reconnecting, clearing, panes in a narrow window, the
project of the tools. Isolated; needs no front app. terminal.py [dark|light] [zh|en]"""
import subprocess, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
with App(theme, language, files={"other/readme-of-other.txt": "x", "website/hello.txt": "hello\n"}) as a:
    T = a.T; root = str(a.project); act = T("Session actions", "会话操作")
    one = a.call("/v1/terminals", {"title": "One", "agent": "shell", "workspace": root, "size": {"cols": 80, "rows": 24}})["id"]
    a.until(lambda: "%" in a.texts() or "$" in a.texts(), "a prompt", 20); out = a.project / "out.txt"
    def works(word): a.type(f"echo {word} > out.txt"); a.until(lambda: out.read_text().strip() == word, f"typing {word}")
    works("first")
    a.choose(act, "%" + T("Release Control", "释放控制")); a.sees(T("You released this terminal.", "已释放控制")); a.shot("released")
    a.type("echo no > out.txt"); time.sleep(.6); assert out.read_text().strip() == "first", "a released terminal takes no keys"
    a.press(T("Request Control", "请求控制")); a.gone(T("You released this terminal.", "已释放控制")); works("second"); a.ok("give the keyboard away and ask for it")
    a.choose(act, "%" + T("Reconnect Terminal", "重新连接终端")); time.sleep(1); a.sees("second"); works("third"); a.ok("reconnect")
    grid = lambda: a.call(f"/v1/terminals/{one}/snapshot")["size"]; before = grid()
    item = "%" + T("Mouse Always Selects Text", "鼠标始终用来选择文字"); a.choose(act, item); a.until(lambda: a.prefs().get("terminalMouseSelects"), "the mouse selects"); works("fourth"); assert grid() == before, "the size of the text stays"; a.choose(act, item); a.until(lambda: not a.prefs().get("terminalMouseSelects"), "and does not"); a.ok("whose mouse it is")

    a.call("/v1/terminals", {"title": "Two", "agent": "shell", "workspace": root, "size": {"cols": 80, "rows": 24}}); a.until(lambda: len(a.prefs()["windows"][0]["groups"][root]["tabs"]) == 2, "two tabs")
    a.press("!One|" + T("Open", "打开")); time.sleep(.4); a.choose(act, "%" + T("Split Right", "向右分屏")); a.until(lambda: "split" in str(a.prefs()["windows"]), "a split"); time.sleep(1); a.shot("wide")
    size = lambda: a.call(f"/v1/terminals/{one}/snapshot")["size"]; wide = size()
    a.press(T("Tools: files, search and git", "工具：文件、搜索与 Git")); a.until(lambda: size()["rows"] < wide["rows"] * .6 and size()["cols"] > wide["cols"] * .9, "panes above each other in a narrow window"); time.sleep(.5); a.shot("narrow")
    a.press(T("Hide tools", "隐藏工具")); a.until(lambda: size() == wide, "beside each other again"); a.ok("panes in a narrow window")
    print("all", len(a.done), "passed")
