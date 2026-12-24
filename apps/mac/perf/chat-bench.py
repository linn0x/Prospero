#!/usr/bin/env python3
"""Late frames in a long conversation while scrolling, resizing and receiving.
Needs BENCH=1 scripts/build-app.sh, a build that measures itself."""
import json, os, pathlib, re, shutil, signal, subprocess, sys, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
history = "history" in sys.argv; words = [a for a in sys.argv[1:] if a != "history"]; theme, language = (words + ["dark", "zh"][len(words):])[:2]; T = lambda en, zh: zh if language == "zh" else en
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"; board = "prospero-test-" + work.name
shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
if shots: shots.mkdir(parents=True, exist_ok=True)
for tool in ("key", "press", "board", "pointer"):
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
def key(code, mods=""): run("key", app.pid, code, mods); time.sleep(.1)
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
(work / "desktop/native.json").write_text(json.dumps({"theme": theme, "language": language, "projects": [str(project)], "glass": "GLASS" not in os.environ or os.environ["GLASS"] != "0"}))
def launch():
    return subprocess.Popen([str(mac / ".build/bench/ProsperoDev.app/Contents/MacOS/Prospero"), "-NSWindow Frame main", "120 100 1180 760 0 0 1470 923"], stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT,
        env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_APP_DAEMON=binary, PROSPERO_PASTEBOARD=board, PROSPERO_CLAUDE_BIN=str(here / "fake-claude.py")))
app = launch()
try:
    until(lambda: call("/v1/health")["status"], "daemon")
    s = call("/v1/agent-sessions", {"agent": "claude", "title": "Login chat", "workspace": str(project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    state = lambda: call("/v1/sessions/" + s)["status"]; idle = lambda: state() not in ("running", "starting", "waiting_permission", "waiting_input")
    items = lambda: call(f"/v1/sessions/{s}/timeline?limit=40")["items"]
    def tell(text): call(f"/v1/agent-sessions/{s}/send", {"text": text, "delivery": None, "attachments": []}); until(lambda: idle() and items()[-1]["body"]["kind"] == "turn_end", text, 30)
    for n in range(60): tell(f"{1000 + n} " + ("guide" if n % 3 == 0 else "turns" if n % 3 == 1 else "short"))
    mark = time.time(); key(18, "c")
    log = lambda: (work / "app.log").read_text()
    until(lambda: "[bench] stream" in log(), "the bench", 60)
    print("\n".join(l for l in log().split("\n") if l.startswith("[bench]")))
    print(subprocess.run(["footprint", "-p", str(app.pid)], capture_output=True, text=True).stdout.split("Footprint:")[1].split("(")[0].strip(), "app footprint")
finally:
    app.terminate(); app.wait(10)
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    time.sleep(.3); shutil.rmtree(work, ignore_errors=True)
