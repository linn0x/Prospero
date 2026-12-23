#!/usr/bin/env python3
"""Records the window while switching tabs, first visits included, and counts
frames in which the terminal area is not completely drawn."""
import json, os, pathlib, shutil, signal, subprocess, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"
for tool in ("key", "flash"):
    if not (mac / f".build/{tool}").exists() or (mac / f".build/{tool}").stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime:
        subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(mac / f".build/{tool}")], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
# The size left by an earlier run must not decide what this one measures.
FRAME = ["-NSWindow Frame main", "120 100 1180 760 0 0 1470 923"]
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        if test(): return
        time.sleep(.03)
    raise SystemExit("timeout: " + what)
(work / "fill.py").write_text('''import os,signal,sys,time
def fill(*_):
    c,r=os.get_terminal_size(0); sys.stdout.write("\\x1b[?25l\\x1b[H\\x1b[2J\\x1b[4"+sys.argv[1]+"m"+"\\r\\n".join([" "*c]*r)); sys.stdout.flush()
signal.signal(signal.SIGWINCH,fill); fill()
while True: time.sleep(1)
''')
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); app = None
try:
    until((data / "connection.json").exists, "daemon"); project = work / "project"; project.mkdir()
    for colour in "124": call("/v1/terminals", {"title": colour * 3, "agent": "custom", "workspace": str(project), "size": {"cols": 113, "rows": 45}, "command": f"/usr/bin/python3 {work}/fill.py {colour}"})
    app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), *FRAME], env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(3)
    rec = subprocess.Popen([str(mac / ".build/flash"), str(app.pid), "9", str(work / "go")], stdout=subprocess.PIPE, text=True)
    until((work / "go").exists, "recorder"); time.sleep(.3)
    # Tabs 2 and 3 are first visits; the rest are returns.
    for n in range(45): subprocess.run([str(mac / ".build/key"), str(app.pid), str((19, 20, 18)[n % 3]), "c"], check=True); time.sleep(.12 if n > 2 else .4)
    if "SHOT" in os.environ:
        import re
        ids = subprocess.run(["swift", "-e", f"import CoreGraphics\nfor w in CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as! [[String:Any]] where w[\"kCGWindowOwnerPID\"] as? Int == {app.pid} {{ print(w[\"kCGWindowNumber\"]!) }}"], capture_output=True, text=True).stdout.split()
        subprocess.run(["screencapture", "-x", "-o", "-l", ids[0], os.environ["SHOT"]])
    result = json.loads(rec.communicate()[0]); print("switches 45", json.dumps(result))
    # What the app thought was open tells a lost key from a wrong picture.
    if result["colours"] != 3 and (mac / ".build/press").exists(): print(subprocess.run([str(mac / ".build/press"), str(app.pid), "="], capture_output=True, text=True).stdout[-1500:])
    failed = result["blank"] > 0 or result["colours"] != 3 or result["frames"] < 100
    print(subprocess.run(["footprint", "-p", str(app.pid)], capture_output=True, text=True).stdout.split("Footprint:")[1].split("(")[0].strip(), "app footprint, three live terminals")
finally:
    if app: app.terminate(); app.wait(10)
    try: call("/v1/shutdown", {})
    except Exception: pass
    try: daemon.wait(5)
    except subprocess.TimeoutExpired: daemon.terminate()
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    shutil.rmtree(work, ignore_errors=True)
if failed: raise SystemExit("FAIL blank frames, or not every terminal was seen")
