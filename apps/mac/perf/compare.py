#!/usr/bin/env python3
"""Frame pacing and 20 MB drain time of the native app on an isolated daemon.
Usage: perf/compare.py [WIDTHxHEIGHT]. Uses PROSPERO_RUST_BINARY or target/release/prosperod-rs."""
import json, os, pathlib, shutil, signal, subprocess, sys, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(tempfile.mkdtemp(prefix="prospero-mac-")); data = work / "daemon"; run = work / "run"; run.mkdir()
rec = mac / ".build/rec"
if not rec.exists() or rec.stat().st_mtime < (here / "rec.swift").stat().st_mtime:
    subprocess.run(["swiftc", "-O", str(here / "rec.swift"), "-o", str(rec)], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(),
        {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=10) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        if test(): return
        time.sleep(.05)
    raise SystemExit("timeout: " + what)
def stop_hosts():
    # The terminal host outlives its daemon by design. This one is ours alone.
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
app = None; sid = None
try:
    until((data / "connection.json").exists, "daemon")
    sid = call("/v1/terminals", {"title": "bench", "agent": "custom", "workspace": str(work), "size": {"cols": 120, "rows": 40},
        "command": f"BLOBS={os.environ.get('BLOBS','1')} /usr/bin/python3 -u {here}/bench.py {run}"})["id"]
    until((run / "ready").exists, "session")
    env = dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en", PROSPERO_ATTACH=sid, PROSPERO_WINDOW=(sys.argv[1:] or ["660x376"])[0])
    log = open(run / "app.log", "w")
    app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero")], env=env, stdout=log, stderr=log)
    until(lambda: "live" in (run / "app.log").read_text(), "attach")
    time.sleep(1.2)
    print(subprocess.run(["footprint", "-p", str(app.pid)], capture_output=True, text=True).stdout.split("Footprint:")[1].split("(")[0].strip(), "app footprint, one live terminal")
    prof = None
    if os.environ.get("PROFILE"):
        host = json.loads(next((data / "terminal-hosts").glob("*/host.json")).read_text())
        prof = subprocess.Popen(["/bin/sh", "-c", f"while [ ! -f {run}/drain ]; do sleep .02; done; sample {host['pid']} 1 1 -mayDie -file {os.environ['PROFILE']} >/dev/null 2>&1"])
    with open(run / "rec", "w") as out: subprocess.run([str(rec), str(app.pid), "6.2", str(run)], stdout=out)
    until((run / "res").exists, "result")
    subprocess.run([sys.executable, str(here / "sum.py"), "Native", str(run)])
finally:
    if (run / "app.log").exists(): print((run / "app.log").read_text()[-600:])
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
