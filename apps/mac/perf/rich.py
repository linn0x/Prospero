#!/usr/bin/env python3
"""What an answer may hold: formulas, notes, wide tables, tags, files; what the
turn says about itself; moving between questions. Isolated, with a fake agent;
needs no front app. rich.py [dark|light] [zh|en]"""
import pathlib, sys, time
from ui import App
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
fake = pathlib.Path(__file__).with_name("fake-claude.py")
with App(theme, language, files={"website/src/hello.txt": "hello file\n", "website/chart.png": "x"}, env={"PROSPERO_CLAUDE_BIN": str(fake)}) as a:
    T = a.T
    s = a.call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": str(a.project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    idle = lambda: a.call("/v1/sessions/" + s)["status"] not in ("running", "starting")
    def tell(text): a.call(f"/v1/agent-sessions/{s}/send", {"text": text, "delivery": None, "attachments": []})
    a.offers(T("Send", "发送")); tell("formulas"); a.sees("宽表末尾", "这是脚注的内容", T("Turn complete", "本轮完成")); a.until(idle, "idle"); a.shot("rich"); words = a.texts()
    for gone in ("$E", "mc^2$", "<div", "<br", "<kbd", "[^1]", "不贵 :rocket:"): assert gone not in words, gone
    for kept in ("只需 $5", "🚀", "Vec<String>", "$HOME :rocket:", "居中", "⌘K"): assert kept in words, kept
    a.ok("formulas, notes, tags and names of pictures")
    name = T("Open file ", "打开文件 "); a.offers(name + "src/hello.txt", name + "chart.png"); assert "etc/passwd" not in a.buttons(); a.press(name + "src/hello.txt"); a.sees("hello file"); a.shot("file"); a.ok("files of an answer")

    tell("slowly"); a.offers(T("Running Bash", "正在运行 Bash") + "  2"); a.shot("doing"); a.until(idle, "idle", 20); a.sees("slept"); a.ok("what is being done")
    tell("nothing"); a.sees(T("Turn complete without an answer", "本轮完成，没有最终答复")); a.until(idle, "idle")
    tell("fail"); a.sees(T("Turn failed without an answer", "本轮失败，没有最终答复")); a.ok("a turn without an answer")

    for n in range(24): a.until(idle, "idle"); tell(f"turns {n}"); a.until(lambda: idle() and sum(i["body"]["kind"] == "turn_end" for i in a.call(f"/v1/sessions/{s}/timeline?limit=100")["items"]) == 5 + n, f"turn {n}")
    rail = T("Questions", "提问导航"); where = lambda n: T(f"{n} of 28", f"第 {n} 个，共 28 个")
    a.sees(where(28)); a.press("^-" + rail); a.sees(where(27)); a.shot("rail")
    for _ in range(12): a.press("^-" + rail)
    a.sees(where(15)); a.shot("rail-middle"); a.press("^" + rail); a.sees(where(16)); a.ok("from question to question")
    print("all", len(a.done), "passed")
