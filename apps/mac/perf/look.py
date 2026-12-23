#!/usr/bin/env python3
"""Pictures of the app with a fixed set of sessions, to compare with the
Electron app or an earlier build. Hovering follows the real pointer: to see it,
move the window under the pointer with LOOK_FRAME. look.py <folder> [dark|light] [zh|en]"""
import json, os, pathlib, shutil, signal, subprocess, sys, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
out = pathlib.Path(sys.argv[1]); theme, language = (sys.argv[2:] + ["dark", "zh"][len(sys.argv) - 2:])[:2]; out.mkdir(parents=True, exist_ok=True)
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"
for tool in ("key", "press", "pointer"):
    exe = mac / f".build/{tool}"
    if not exe.exists() or exe.stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(exe)], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if test(): return
        except (OSError, ValueError, KeyError): pass
        time.sleep(.05)
    raise SystemExit("FAIL " + what)
def shot(name):
    time.sleep(.45); lines = subprocess.run([str(mac / ".build/pointer"), str(app.pid), "windows"], capture_output=True, text=True).stdout.split("\n")
    x, y, w, h = map(int, next(l for l in lines if l).split()[1:5]); subprocess.run(["screencapture", "-x", "-o", "-l", next(l for l in lines if l).split()[0], str(out / f"{name}.png")])
def key(code, mods=""): subprocess.run([str(mac / ".build/key"), str(app.pid), str(code), mods]); time.sleep(.12)
def pointer(*a): subprocess.run([str(mac / ".build/pointer"), str(app.pid), *map(str, a)])
projects = [work / n for n in ("website", "backend")]; [p.mkdir() for p in projects]
(work / "desktop").mkdir(); (work / "desktop/native.json").write_text(json.dumps({"theme": theme, "language": language, "projects": [str(p) for p in projects], "collapsed": [f"project/{projects[1]}"]}))
app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), "-NSWindow Frame main", os.environ.get("LOOK_FRAME", "120 100 1180 760 0 0 1470 923")], stdout=open(work / "log", "w"), stderr=subprocess.STDOUT,
    env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_APP_DAEMON=binary))
try:
    until(lambda: call("/v1/health")["status"], "daemon")
    ids = [call("/v1/terminals", {"title": t, "agent": "custom", "workspace": str(projects[p]), "size": {"cols": 100, "rows": 30}, "command": f"printf 'Ready: {t}\\n'; cat"})["id"]
        for t, p in (("Fix login redirect", 0), ("Update dependencies", 0), ("Landing page copy", 0), ("API rate limits", 1), ("Database migration", 1))]
    until(lambda: call("/v1/sessions/summary")["active"] == 5, "sessions"); time.sleep(1.2)
    key(18, "c"); time.sleep(.6); shot("main")
    key(40, "c"); shot("palette"); key(53)
    key(45, "c"); time.sleep(1.6); shot("new-session"); key(53); time.sleep(.4)
    key(43, "c"); shot("settings"); key(13, "c")
    key(11, "c"); shot("rail"); key(11, "c"); shot("hover")
    key(2, "c"); time.sleep(1); shot("split")
    print("ok", out)
finally:
    app.terminate(); app.wait(10)
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    print("\n".join(l for l in (work / "log").read_text().split("\n") if "TSM" not in l and "IMK" not in l)[-500:]); shutil.rmtree(work, ignore_errors=True)
