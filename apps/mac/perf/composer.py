#!/usr/bin/env python3
"""The message field: one button that sends and stops, what was asked last,
files after @, commands after a slash. Isolated, with a fake agent; needs no
front app. composer.py [dark|light] [zh|en]"""
import pathlib, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/src/auth/login.ts": "export {}\n", "website/src/app.ts": "\n", "website/README.md": "# site\n", "website/my notes.txt": "x\n"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T
    s = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": str(a.project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    state = lambda: a.call("/v1/sessions/" + s)["status"]; idle = lambda: state() not in ("running", "starting")
    field, send, stop = T("Message", "消息"), T("Send", "发送"), T("Stop this turn", "停止本轮")
    names = lambda: a.buttons().split("\n")
    draft = lambda: a.prefs().get("drafts", {}).get(s, {}).get("text", "")
    def write(text): a.press("~" + field); a.run("type", a.app.pid, text, "-"); time.sleep(.2)
    def clear(): a.press(f":{field}="); a.until(lambda: draft() == "", "an empty field")
    a.offers(send); a.shot("composer")

    write("wait here"); a.run("key", a.app.pid, 36, ""); a.until(lambda: state() == "running", "a turn that runs"); a.sees("working")
    a.offers(stop); assert send not in names(), "nothing to send, so the button stops"; a.shot("composer-busy")
    write("more"); a.offers(send); assert stop not in names(), "with something written it sends"
    clear(); a.offers(stop); a.press(stop); a.sees(T("Turn stopped", "本轮已停止")); a.until(idle, "idle"); a.offers(send); a.ok("one button sends and stops")

    a.press("~" + field); a.run("key", a.app.pid, 126, ""); a.until(lambda: draft() == "wait here", "what was asked comes back"); clear(); a.ok("the arrow brings back what was asked")

    write("look at @log"); a.offers("@login.ts"); a.shot("composer-files"); a.press("@login.ts"); a.until(lambda: draft() == "look at @src/auth/login.ts ", "the file is named")
    write("and @notes"); a.offers("@my notes.txt"); a.run("key", a.app.pid, 36, ""); a.until(lambda: draft() == "look at @src/auth/login.ts and `my notes.txt` ", "a name with a space")
    assert idle() and len(a.call(f"/v1/sessions/{s}/timeline?limit=40")["items"]) == 3, "Return chose the file and sent nothing"; clear(); a.ok("files after @")

    write("/"); a.offers("/new", "/model", "/review", "/archive"); a.shot("composer-commands"); write("re"); a.offers("/review", "/rename"); assert "/new" not in names()
    # The row is gone by the time its press is answered.
    a.run("press", a.app.pid, "/review"); a.sees(T("No Git repository", "不是 Git 仓库")); a.until(lambda: draft() == "", "the command leaves nothing behind"); a.ok("commands after a slash")
    write("/compact"); assert not any(n.startswith("/") for n in names()), "an unknown command is the agent's"; a.run("key", a.app.pid, 36, "")
    a.until(lambda: any(i["preview"] == "/compact" for i in a.call(f"/v1/sessions/{s}/timeline?limit=40")["items"]), "sent as it is"); a.until(idle, "idle"); a.ok("other commands go to the agent")
    print("all", len(a.done), "passed")
