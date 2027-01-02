#!/usr/bin/env python3
"""A conversation from the first message to the last: streaming, approvals,
questions, stopping, queueing, a restarted daemon, drafts, find. Real keys, a
fake agent (fake-claude.py), isolated data and clipboard. chat.py [dark|light] [zh|en] [history]
With "history": a long conversation, opened, scrolled and read while it grows."""
import json, os, pathlib, re, shutil, signal, subprocess, sys, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
history = "history" in sys.argv; words = [a for a in sys.argv[1:] if a != "history"]; theme, language = (words + ["dark", "zh"][len(words):])[:2]; T = lambda en, zh: zh if language == "zh" else en
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"; board = "prospero-test-" + work.name
shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
if shots: shots.mkdir(parents=True, exist_ok=True)
for tool in ("key", "press", "board", "pointer", "type"):
    out = mac / f".build/{tool}"
    if not out.exists() or out.stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(out)], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def connection(): return json.loads((data / "connection.json").read_text())
def call(path, body=None):
    c = connection(); r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=12):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if test(): return
        except (OSError, ValueError, KeyError, IndexError, StopIteration): pass
        time.sleep(.05)
    shot("failed"); raise SystemExit(f"--- on screen\n{texts()[-600:]}\n--- log\n{(work / 'app.log').read_text()[-500:]}\n--- entries\n" + "\n".join(str((i["body"]["kind"], i["body"].get("state") or i["body"].get("finish"), i["preview"][:50])) for i in items()[-6:]) + f"\nstatus {state()}\nFAIL {what}")
def run(tool, *args): return subprocess.run([str(mac / f".build/{tool}"), *map(str, args)], capture_output=True, text=True)
def key(code, mods=""):
    # Shortcuts reach only the front app.
    if "c" in mods:
        front = subprocess.run("lsappinfo info -only pid $(lsappinfo front)", shell=True, capture_output=True, text=True).stdout
        if f"={app.pid}" not in front.replace(" ", ""): raise SystemExit("INTERRUPTED: another program is in front; run this again on an idle Mac")
    run("key", app.pid, code, mods); time.sleep(.1)
def press(title): return run("press", app.pid, title).returncode == 0
def texts(): return run("press", app.pid, "=").stdout
def windows(): return [l.split() for l in run("pointer", app.pid, "windows").stdout.split("\n") if l]
def shot(name):
    if shots: time.sleep(.4); subprocess.run(["screencapture", "-x", "-o", "-l", windows()[0][0], str(shots / f"{name}.png")])
def paste(text): run("board", board, text); key(9, "c")
def up(pages=1): [key(116) for _ in range(pages)]
def place(text): return float(run("press", app.pid, "@" + text).stdout)
def say(text): paste(text); key(36)
done = []
def ok(name): done.append(name); print("ok  ", name, flush=True)
project = work / "website"; project.mkdir(); (work / "desktop").mkdir()
(work / "desktop/native.json").write_text(json.dumps({"theme": theme, "language": language, "projects": [str(project)]}))
def launch():
    return subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), "-NSWindow Frame main", "120 100 1180 760 0 0 1470 923"], stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT,
        env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_APP_DAEMON=binary, PROSPERO_PASTEBOARD=board, PROSPERO_CLAUDE_BIN=str(here / "fake-claude.py")))
app = launch()
try:
    until(lambda: call("/v1/health")["status"], "daemon")
    s = call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": str(project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    state = lambda: call("/v1/sessions/" + s)["status"]; idle = lambda: state() not in ("running", "starting", "waiting_permission", "waiting_input")
    items = lambda: call(f"/v1/sessions/{s}/timeline?limit=40")["items"]
    if history:
        def tell(text): call(f"/v1/agent-sessions/{s}/send", {"text": text, "delivery": None, "attachments": []}); until(lambda: idle() and items()[-1]["body"]["kind"] == "turn_end", text, 30); 
        for n in range(30): tell(f"{1000 + n} " + ("guide" if n % 5 == 0 else "turns" if n % 5 == 3 else "short"))
        time.sleep(.5); key(18, "c"); began = time.time(); until(lambda: "echo 1029" in texts(), "the end of the conversation"); print(f"      open and read through accessibility {1000 * (time.time() - began):.0f} ms"); assert "1002 short" not in texts()
        shot("history-end")
        for _ in range(12):
            if "1000 guide" in texts(): break
            key(115); time.sleep(.3)
        until(lambda: "1000 guide" in texts(), "scrolling up reaches the first message"); shot("history-start"); ok("older messages")
        key(119); until(lambda: "echo 1029" in texts(), "back at the end")
        app.terminate(); app.wait(10); app = launch(); until(lambda: "echo 1029" in texts(), "again", 20); assert "1001 short" not in texts()
        key(3, "c"); time.sleep(.3); run("type", app.pid, "1001 short"); until(lambda: re.search(r"\n1 / 2\+?\n", texts()) and "1001 short" in texts(), "words in a message that was not loaded"); shot("history-find"); key(53); ok("find in older messages")
        key(119); until(lambda: "echo 1029" in texts(), "back at the end"); say("stream"); until(lambda: "第 9 节" in texts(), "a growing answer"); assert not idle(), "it is still growing"
        up(); time.sleep(.3); before = place("stream"); time.sleep(1.2); assert not idle(); after = place("stream"); assert before == after, f"text moved while reading {before} {after}"; shot("history-reading")
        until(idle, "end", 30); time.sleep(.5); assert place("stream") == before, "the end of the turn moved the text"; assert press(T("Jump to Latest", "回到最新")); until(lambda: T("Jump to Latest", "回到最新") not in run("press", app.pid, "-").stdout, "at the end"); ok("text stays while the answer grows")
        print("all", len(done), "passed"); raise SystemExit
    time.sleep(1); key(18, "c"); until(lambda: T("Say what", "说说你想") in texts(), "the empty conversation")
    say("please guide me through the login fix"); until(lambda: "redirectAfterLogin" in texts() and T("Turn complete", "本轮完成") in texts(), "an answer"); until(idle, "idle")
    assert "session.save(); // 先保存" in texts() and "外部地址" in texts(), "code and table are on screen"; ok("message and answer"); shot("chat")
    latest = T("Jump to Latest", "回到最新"); buttons = lambda: run("press", app.pid, "-").stdout
    paste("line\n" * 9); time.sleep(.5); assert latest not in buttons(), "a taller field leaves the end in view"; key(0, "c"); key(51); time.sleep(.5); assert latest not in buttons(), "and so does a shorter one"; ok("the end stays in view")
    # A picture alone on the clipboard can be pasted, whatever the user's own clipboard holds.
    run("board", board); key(9, "c"); picture = T("Pasted picture.png", "粘贴的图片.png"); until(lambda: picture in buttons(), "the picture"); assert press(T("Remove ", "移除 ") + picture) or press(picture); until(lambda: picture not in buttons(), "the picture is gone"); ok("paste a picture")
    button = T("Ran 1 command · read 1 file", "运行 1 条命令 · 读取 1 个文件"); step = T("Ran", "运行") + " npm test"; assert press(button), "work button"; until(lambda: step in buttons(), "the work unfolds"); assert T("Read", "读取") + " src/login.ts" in buttons() and "12 passed" not in texts(), "a step is one line that says what ran"; up(); shot("chat-process")
    assert press("+问题出在"); key(8, "c"); copied = run("board", board, "-").stdout
    assert "问题出在 redirectAfterLogin()：" in copied and not any(c in copied for c in "\u2009\u200a\u2028"), repr(copied[:300]); ok("copied text has nothing invisible in it"); key(119)
    assert press(step); until(lambda: T("Output", "输出") + "\n" in texts() and "12 passed" in texts(), "output of a tool"); shot("chat-step"); assert press(button); until(lambda: "12 passed" not in texts() and step not in buttons(), "the work folds"); ok("work and tool output")

    say("approve this"); until(lambda: T("Check whether", "请确认这项") in texts(), "approval card"); shot("chat-permission"); assert press(T("Deny", "拒绝")); until(lambda: "refused" in texts(), "denied"); until(idle, "idle")
    say("approve this"); until(lambda: T("Check whether", "请确认这项") in texts(), "second approval"); assert press(T("Allow Once", "允许一次")); until(lambda: "allowed" in texts(), "allowed"); until(idle, "idle"); ok("approvals")
    say("question"); until(lambda: T("The agent needs", "Agent 需要") in texts(), "question card"); assert press(T("Submit", "提交回答")); until(lambda: T("Answer every", "请先回答") in texts(), "an answer is required")
    assert press("方案 B") and press("测试") and press("文档"); shot("chat-question"); assert press(T("Submit", "提交回答")); until(lambda: '"方案 B"' in texts() and "文档" in texts(), "answers arrive"); until(idle, "idle")
    say("question"); until(lambda: T("The agent needs", "Agent 需要") in texts(), "question again"); assert press(T("Cancel Question", "取消问题")); until(idle, "question cancelled"); ok("questions")

    say("wait"); until(lambda: state() == "running" and "working" in texts(), "a long turn"); say("111 later"); until(lambda: len(call(f"/v1/agent-sessions/{s}/queue")["items"]) == 1, "queued"); until(lambda: T("Send now to steer the agent", "现在引导") in run("press", app.pid, "-").stdout, "queue row"); shot("chat-queue")
    assert press(T("Stop the current turn", "停止当前轮次")), "stop button"; until(lambda: T("Turn stopped", "本轮已停止") in texts(), "stopped"); until(lambda: "echo 111 later" in texts(), "the queued message follows"); until(idle, "idle"); ok("queue and stop")

    say("stream"); until(lambda: "第 3 节" in texts(), "text while it arrives"); assert not idle(); shot("chat-stream")
    def crash(): old = connection()["pid"]; os.kill(old, signal.SIGKILL); until(lambda: connection()["pid"] != old and call("/v1/health")["status"], "daemon again", 20)
    # The screen is up to a second ahead of the store, and a killed daemon keeps only what it stored.
    until(lambda: "第 3 节" in items()[-1]["preview"], "the store has it within a second", 4)
    crash(); until(lambda: call("/v1/sessions/" + s)["lifecycle"] == "archived", "an interrupted conversation is archived")
    call(f"/v1/sessions/{s}/resume", {"nativeId": None}); time.sleep(1.5); key(18, "c"); until(lambda: "第 3 节" in texts(), "its messages are there after resuming"); say("333 again"); until(lambda: "echo 333 again" in texts(), "and it goes on", 20); until(idle, "idle"); ok("daemon crash during an answer")

    say("colors"); until(lambda: "red words" in texts() and "the plan" in texts(), "plain words"); assert "[31m" not in texts(); until(idle, "idle"); ok("no color codes")

    say("fail"); until(lambda: "boom" in texts() and T("Turn failed", "本轮失败") in texts(), "failure"); until(idle, "idle"); ok("failed turn")
    say("stream"); until(lambda: "第 40 节" in texts(), "a long answer to its end", 60); until(idle, "idle"); assert "item" in texts(); ok("answer longer than a preview")
    key(3, "c"); time.sleep(.2); [key(c) for c in (20, 20, 20)]; until(lambda: re.search(r"\n1 / [1-9]\d*\+?\n", texts()), "find"); key(36); shot("chat-find"); key(53); ok("find")

    key(45, "c"); until(lambda: T("Create Session", "创建会话") in run("press", app.pid, "-").stdout, "the form"); time.sleep(1); shot("chat-new"); before = call("/v1/sessions/summary")["active"]; key(36)
    until(lambda: call("/v1/sessions/summary")["active"] == before + 1 and T("Say what", "说说你想") in texts(), "a conversation from the form", 20); say("444"); until(lambda: "echo 444" in texts(), "its first answer"); key(13, "c"); until(lambda: "echo 333 again" in texts() or "第 40 节" in texts(), "back"); ok("new conversation from the form")
    paste("333 draft"); until(lambda: json.loads((work / "desktop/native.json").read_text())["drafts"][s]["text"] == "333 draft", "draft is kept")
    app.terminate(); app.wait(10); app = launch(); until(lambda: "333 draft" in texts(), "draft and conversation return", 20); ok("draft after a restart")
    call(f"/v1/sessions/{s}/archive", {"nativeId": call("/v1/sessions/" + s)["nativeSession"]["nativeId"]})
    time.sleep(1)
    if "333 draft" not in texts(): assert press(T("Archived Sessions…", "已归档的会话…")); time.sleep(.6); key(36)
    until(lambda: call("/v1/sessions/" + s)["lifecycle"] == "archived" and T("Resume", "恢复") in run("press", app.pid, "-").stdout.split("\n"), "an archived conversation can still be read"); shot("chat-archived"); assert press(T("Resume", "恢复")); until(lambda: call("/v1/sessions/" + s)["lifecycle"] != "archived" and T("Send", "发送") in run("press", app.pid, "-").stdout.split("\n"), "resumed", 20)
    until(lambda: "333 draft" in texts(), "the draft is still there"); time.sleep(.5); key(36); until(lambda: "echo 333 draft" in texts(), "and can be sent", 20); ok("resume from the conversation")
    say("twice"); until(lambda: idle() and "second half" in texts(), "second block", 20); kept = [i["preview"] for i in items()[-5:] if i["body"]["kind"] in ("message", "reasoning")]; assert kept == ["twice", "first half", "pause", "second half"], kept; ok("text, reasoning, text without a tool")
    skill = project / ".claude/skills/sweep-777"; skill.mkdir(parents=True); (skill / "SKILL.md").write_text("---\nname: sweep-777\ndescription: Sweeps the test floor\n---\nSweep.\n")
    paste("222 $sweep-7"); until(lambda: "$sweep-777" in run("press", app.pid, "-").stdout.split("\n"), "suggestions"); shot("chat-skills"); key(36); until(lambda: "222 $sweep-777" in texts(), "the chosen skill"); assert idle(), "Return sent the message"
    key(36); until(lambda: idle() and items()[-1]["body"]["kind"] == "turn_end" and any("222 $sweep-777" in i["preview"] for i in items()[-4:]), "sent with the skill", 20); ok("skills after $")
    print("all", len(done), "passed")
finally:
    app.terminate(); app.wait(10)
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    time.sleep(.3); shutil.rmtree(work, ignore_errors=True)
