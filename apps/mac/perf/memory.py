#!/usr/bin/env python3
"""App memory with one and with several terminals that were all on screen once,
by kind. Chooses tabs through accessibility, so it does not need the front
window. memory.py [app] [WIDTHxHEIGHT] [terminals]"""
import json, os, pathlib, re, shutil, signal, subprocess, sys, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
words = sys.argv[1:]; size = next((w for w in words if re.fullmatch(r"\d+x\d+", w)), "1180x760"); count = int(next((w for w in words if w.isdigit()), 3))
app_path = next((w for w in words if "/" in w), str(mac / ".build/ProsperoDev.app"))
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"
press = mac / ".build/press"
if not press.exists() or press.stat().st_mtime < (here / "press.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / "press.swift"), "-o", str(press)], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        value = test()
        if value: return value
        time.sleep(.05)
    raise SystemExit("FAIL " + what)
def measure(label):
    time.sleep(2)
    out = subprocess.run(["footprint", "-p", str(app.pid)], capture_output=True, text=True).stdout; kinds = {}
    for value, unit, name in re.findall(r"^\s*(\d+) (B|KB|MB)\s+\d+ \S+\s+\d+ \S+\s+\d+\s+(.+?)\s*$", out, re.M): kinds[name] = kinds.get(name, 0) + int(value) / {"B": 1 << 20, "KB": 1024, "MB": 1}[unit]
    maps = subprocess.run(["vmmap", str(app.pid)], capture_output=True, text=True).stdout
    pictures = re.findall(r"^IOSurface.*?SurfaceID: \S+\s+(\d+x\d+)", maps, re.M)
    total = out.split("Footprint:")[1].split("(")[0].strip()
    print(f"{label}: {total};", ", ".join(f"{name} {value:.0f}" for name, value in sorted(kinds.items(), key=lambda k: -k[1])[:6]), f"; window pictures {len(pictures)} {sorted(set(pictures))}", flush=True)
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); app = None
try:
    until((data / "connection.json").exists, "daemon"); project = work / "project"; project.mkdir()
    names = [str(n) * 3 for n in range(1, count + 1)]
    for name in names: call("/v1/terminals", {"title": name, "agent": "custom", "workspace": str(project), "size": {"cols": 113, "rows": 45}, "command": f"echo ready {name}; exec sleep 600"})
    app = subprocess.Popen([app_path + "/Contents/MacOS/Prospero", "-NSWindow Frame main", "60 60 " + size.replace("x", " ") + " 0 0 1470 923"], env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en"), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    def ask(what): return subprocess.run([str(press), str(app.pid), what], capture_output=True, text=True)
    def show(name):
        title = until(lambda: next((t for t in ask("-").stdout.split("\n") if t.startswith(name) and "lose" not in t), None), "tab " + name)
        assert ask(title).returncode == 0; until(lambda: "ready " + name in ask("=").stdout, "terminal " + name); time.sleep(.4)
    show(names[0]); measure("1 terminal")
    for name in names[1:] + names: show(name)
    measure(f"{count} terminals")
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
