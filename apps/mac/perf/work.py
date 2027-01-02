#!/usr/bin/env python3
"""The work of a turn: what was done in a few words, steps of one kind on one
line, requests answered from the keyboard, a message written again. Isolated,
with a fake agent; needs no front app. work.py [dark|light] [zh|en]"""
import pathlib, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/src/login.ts": "export {}\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T
    s = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": str(a.project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    idle = lambda: a.call("/v1/sessions/" + s)["status"] not in ("running", "starting")
    names = lambda: a.buttons().split("\n")
    draft = lambda: a.prefs().get("drafts", {}).get(s, {}).get("text", "")
    field = T("Message", "消息")
    def tell(text): a.call(f"/v1/agent-sessions/{s}/send", {"text": text, "delivery": None, "attachments": []})
    def key(code): a.press("~" + field); a.run("key", a.app.pid, code, "")

    a.offers(T("Send", "发送")); tell("explore the login"); a.sees("explored"); a.until(idle, "idle")
    work = T("Ran 1 command · edited 2 files · read 3 files", "运行 1 条命令 · 编辑 2 个文件 · 读取 3 个文件")
    a.offers(work); a.shot("work"); assert not any(n.startswith(T("Work", "查看过程") + "  ") for n in names()), "the count alone says nothing"; a.ok("what was done, in a few words")

    a.press(work); looked = T("Explored 3 files, 2 searches", "浏览 3 个文件，2 次搜索"); edited = T("Edited", "编辑") + " src/login.ts"; other = T("Edited", "编辑") + " src/app.ts"
    a.offers(looked, T("Ran", "运行") + " npm test", edited, other); a.shot("work-open")
    read = T("Read", "读取") + " src/session.ts"; assert read not in names() and names().count(edited) == 1, "steps of one kind are one line"
    a.press(looked); a.offers(read, T("Read", "读取") + " src/app.ts", T("Searched", "搜索") + " redirect"); a.shot("work-group")
    a.press(looked); a.until(lambda: read not in names(), "the group folds"); a.press(edited); a.until(lambda: names().count(edited) == 4, "each change to the file"); a.press(edited)
    a.press(work); a.until(lambda: looked not in names(), "the work folds"); a.ok("steps of one kind are one line")

    ask = T("Check whether", "请确认这项")
    tell("approve this"); a.sees(ask); a.shot("work-ask"); key(53); a.sees("refused"); a.until(idle, "idle")
    tell("approve this"); a.sees(ask); key(36); a.sees("allowed"); a.until(idle, "idle")
    # What is written is sent, whatever waits.
    tell("approve this"); a.sees(ask); a.press("~" + field); a.run("type", a.app.pid, "hold on", "-"); a.until(lambda: draft() == "hold on", "something written"); a.run("key", a.app.pid, 53, ""); time.sleep(.8); assert a.call("/v1/sessions/" + s)["status"] == "waiting_permission" and draft() == "hold on", "Escape leaves what is written"
    a.press(f":{field}="); a.until(lambda: draft() == "", "an empty field"); a.press(T("Allow Once", "允许一次")); a.until(idle, "idle"); a.ok("requests answered from the keyboard")

    a.press(T("Write It Again", "取回修改")); a.until(lambda: draft() == "explore the login", "the first message is in the field"); a.shot("work-again"); a.press(f":{field}="); a.ok("a message written again")

    tell("guide"); a.until(idle, "idle", 20); few = T("Ran 1 command · read 1 file", "运行 1 条命令 · 读取 1 个文件"); a.offers(few); a.press(few)
    a.offers(T("Read", "读取") + " src/login.ts", T("Ran", "运行") + " npm test"); a.ok("a few steps stay as they are")
    print("all", len(a.done), "passed")
