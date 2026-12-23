#!/usr/bin/env python3
"""Drives the native terminal with real key events: typing, live resize, and
recovery after the daemon is killed and restarted."""
import json, os, pathlib, shutil, signal, subprocess, sys, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(tempfile.mkdtemp(prefix="prospero-mac-")); data = work / "daemon"; log = work / "app.log"; echo = work / "typed"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(),
        {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=10) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        if test(): return True
        time.sleep(.05)
    raise SystemExit(f"FAIL {what}\n{log.read_text() if log.exists() else ''}")
def stop_hosts():
    # The terminal host outlives its daemon by design. This one is ours alone.
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
def serve(): return subprocess.Popen([binary, "serve", "--data-dir", str(data)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
def typed(): return echo.read_text() if echo.exists() else ""
KEYS = {"1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "\n": 36}
def press(text):
    for ch in text: subprocess.run([str(mac / ".build/key"), str(app.pid), str(KEYS[ch]), ""], check=True); time.sleep(.03)
program = '''import os,sys,signal,time
def size(*_): open(sys.argv[1]+"/size","a").write("%dx%d\\n"%tuple(os.get_terminal_size(0)))
signal.signal(signal.SIGWINCH,size);size();print("READY",flush=True)
for line in sys.stdin: open(sys.argv[1]+"/typed","a").write(line)
'''
(work / "p.py").write_text(program)
daemon = serve(); app = None; sid = None; ok = {}
try:
    until((data / "connection.json").exists, "daemon")
    sid = call("/v1/terminals", {"title": "interact", "agent": "custom", "workspace": str(work), "size": {"cols": 120, "rows": 40},
        "command": f"/usr/bin/python3 -u {work}/p.py {work}"})["id"]
    until((work / "size").exists, "session")
    app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero")], stdout=open(log, "w"), stderr=subprocess.STDOUT,
        env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en", PROSPERO_ATTACH=sid, PROSPERO_WINDOW="660x376"))
    until(lambda: "live" in log.read_text(), "attach"); time.sleep(.8)
    opened = (work / "size").read_text().split(); assert len(opened) == 2, f"attaching resized the session more than once: {opened}"
    press("123\n"); ok["typing"] = until(lambda: typed() == "123\n", "typing")
    before = (work / "size").read_text().split()
    script = f'tell application "System Events" to tell (first process whose unix id is {app.pid}) to set size of window 1 to {{{{%d, %d}}}}'
    for w, h in [(760, 460), (820, 500), (900, 560)]: subprocess.run(["osascript", "-e", script.format() % (w, h)], check=True, stdout=subprocess.DEVNULL)
    time.sleep(1); sizes = (work / "size").read_text().split(); ok["sizes"] = sizes
    assert sizes[-1] != before[-1], "resize did not reach the session"
    daemon.send_signal(signal.SIGKILL); daemon.wait(); until(lambda: "reconnecting" in log.read_text(), "disconnect")
    start = time.time(); daemon = serve(); seen = log.read_text().count("live")
    until(lambda: log.read_text().count("live") > seen, "reconnect", 20); ok["reconnectMs"] = round((time.time() - start) * 1000)
    time.sleep(.5); press("45\n"); ok["typingAfterReconnect"] = until(lambda: typed() == "123\n45\n", "typing after reconnect: " + repr(typed()))
    print(json.dumps(ok))
finally:
    if app: app.terminate(); app.wait(10)
    if sid:
        try: call(f"/v1/terminals/{sid}/close", {})
        except Exception as e: print("close", e)
    try: call("/v1/shutdown", {})
    except Exception: pass
    try: daemon.wait(10)
    except subprocess.TimeoutExpired: daemon.terminate()
    stop_hosts()
    shutil.rmtree(work, ignore_errors=True)
