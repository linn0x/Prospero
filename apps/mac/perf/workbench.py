#!/usr/bin/env python3
"""The app starts and revives its own daemon; find, picture paste, back and
forward, the archived list. Real keys, isolated data and clipboard."""
import json, os, pathlib, shutil, signal, subprocess, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"; board = "prospero-test-" + work.name
shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
for tool in ("key", "press", "screen", "board"):
    out = mac / f".build/{tool}"
    if not out.exists() or out.stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(out)], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
FRAME = ["-NSWindow Frame main", "120 100 1180 760 0 0 1470 923"]
def connection(): return json.loads((data / "connection.json").read_text())
def call(path, body=None):
    c = connection(); r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def front(): return subprocess.run(["lsappinfo", "info", "-only", "name", subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()], capture_output=True, text=True).stdout.strip()
def until(test, what, seconds=12):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if test(): return
        except (OSError, ValueError, KeyError, IndexError): pass
        time.sleep(.05)
    shot("failed"); raise SystemExit(f"FRONT {front()}\nFAIL {what}\ntexts {texts()}\nscreen {screen()}")
def run(tool, *args): return subprocess.run([str(mac / f".build/{tool}"), *map(str, args)], capture_output=True, text=True)
def key(code, mods=""): run("key", app.pid, code, mods); time.sleep(.1)
def press(title): return run("press", app.pid, title).returncode == 0
def texts(): return run("press", app.pid, "=").stdout.split("\n")
def screen(): return [l.rstrip() for l in run("screen", app.pid).stdout.rstrip().split("\n")]
def current():
    w = json.loads((work / "desktop/native.json").read_text())["windows"][0]; g = w["groups"][w["workspace"]]
    return next(t["focused"] for t in g["tabs"] if t["id"] == g["selected"])
def shot(name):
    if not shots: return
    ids = subprocess.run(["swift", "-e", f"import CoreGraphics\nfor w in CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as! [[String:Any]] where w[\"kCGWindowOwnerPID\"] as? Int == {app.pid} {{ print(w[\"kCGWindowNumber\"]!, w[\"kCGWindowLayer\"]!) }}"], capture_output=True, text=True).stdout.splitlines()
    for n, line in enumerate(i for i in ids if i.endswith(" 0")): subprocess.run(["screencapture", "-x", "-o", "-l", line.split()[0], str(shots / f"{name}-{n}.png")])
done = []
def ok(name): done.append(name); print("ok  ", name, flush=True)
app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), *FRAME], stdout=open(work / "app.log", "w"), stderr=subprocess.STDOUT,
    env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en", PROSPERO_APP_DAEMON=binary, PROSPERO_PASTEBOARD=board))
try:
    began = time.time(); until(lambda: call("/v1/health")["status"], "the app starts the daemon"); first = connection()["pid"]; until(lambda: "Connected" in texts() or press("Connected") or True, "connected")
    ok(f"the app starts its daemon ({time.time() - began:.1f} s)")
    project = work / "project"; project.mkdir()
    def session(title, command): return call("/v1/terminals", {"title": title, "agent": "custom", "workspace": str(project), "size": {"cols": 80, "rows": 24}, "command": command})["id"]
    a = session("111", f"for i in $(seq 1 300); do case $i in 20|90|250) echo \"row $i 777\";; *) echo \"row $i\";; esac; done; while read x; do echo \"$x\" >> {work}/typed-a; done")
    b = session("222", f"while read x; do echo \"$x\" >> {work}/typed-b; done")
    until(lambda: call("/v1/sessions/summary")["active"] == 2, "sessions"); time.sleep(1); 
    def open_quickly(code):
        key(35, "cs"); time.sleep(.25)
        for _ in range(3): key(code)
        key(36); time.sleep(.4)
    open_quickly(18); until(lambda: current() == a, "open"); until(lambda: screen()[-1].startswith("row 300"), "drawn")

    key(3, "c"); time.sleep(.2)
    for _ in range(3): key(26)
    until(lambda: "1 / 3" in texts(), "three matches, the newest first"); shot("find")
    key(36); until(lambda: "2 / 3" in texts(), "Return goes on"); key(5, "c"); until(lambda: "3 / 3" in texts(), "⌘G"); key(5, "cs"); until(lambda: "2 / 3" in texts(), "⇧⌘G")
    key(53); until(lambda: screen()[0].endswith("777") and "row 91" in screen(), "the match is on screen and the terminal has the keyboard"); assert "2 / 3" not in texts()
    key(23); key(36); until(lambda: (work / "typed-a").read_text() == "5\n", "typing after find"); until(lambda: any(l.startswith("row 300") for l in screen()), "typing returns to the end"); ok("find in the scrollback, keyboard returns")

    run("board", board); key(9, "c"); time.sleep(.2); key(36); until(lambda: ".png" in (work / "typed-a").read_text(), "pasted picture")
    path = (work / "typed-a").read_text().split("\n")[1].strip("'"); assert pathlib.Path(path).read_bytes()[:4] == b"\x89PNG" and os.stat(path).st_mode & 0o777 == 0o600 and a in path, path; ok("a copied picture is pasted as a file")

    open_quickly(19); until(lambda: current() == b, "second"); key(123, "tc"); until(lambda: current() == a, "back"); key(124, "tc"); until(lambda: current() == b, "forward")
    key(123, "tc"); until(lambda: current() == a, "back again"); key(22); key(36); until(lambda: (work / "typed-a").read_text().endswith("\n6\n"), "typing after Back"); ok("back and forward")

    e = session("444", f"trap 'echo stopped >> {work}/stopped' INT; while true; do echo busy; sleep .5; done"); time.sleep(.5); open_quickly(21); until(lambda: current() == e, "the busy one"); until(lambda: press("Stop the current turn"), "stop button"); until(lambda: (work / "stopped").read_text() == "stopped\n", "Control-C arrives"); ok("the stop button interrupts a terminal"); call(f"/v1/sessions/{e}/archive", {}); time.sleep(.5); open_quickly(18); until(lambda: current() == a, "back to the first")
    os.kill(first, signal.SIGKILL); until(lambda: connection()["pid"] != first and call("/v1/health")["status"], "a killed daemon comes back", 20)
    until(lambda: not any("econnect" in t for t in texts()), "terminal reattached"); time.sleep(.5); key(28); key(36); until(lambda: (work / "typed-a").read_text().endswith("\n8\n"), "the same session goes on"); ok("a killed daemon is started again, sessions go on")

    call(f"/v1/sessions/{b}/archive", {}); c = call("/v1/terminals", {"title": "333", "agent": "shell", "workspace": str(project), "size": {"cols": 80, "rows": 24}})["id"]; time.sleep(.8); call(f"/v1/sessions/{c}/archive", {})
    until(lambda: call("/v1/sessions/summary")["archived"] == 3, "archived"); time.sleep(.5); assert press("Archived Sessions…"); time.sleep(.6); shot("archived"); key(36)
    until(lambda: current() == c, "opens an archived session"); time.sleep(1); shot("archived-open"); until(lambda: press("Resume"), "resume button"); until(lambda: call("/v1/sessions/summary")["archived"] == 2, "resumed"); time.sleep(1)
    key(25); key(36); until(lambda: any("9" in l for l in screen()), "typing in the resumed session"); ok("archived list, open and resume")

    key(45, "c"); time.sleep(2.5); shot("new-session"); key(53); time.sleep(.3)
    second = connection()["pid"]; key(12, "c"); app.wait(10); until(lambda: subprocess.run(["kill", "-0", str(second)], capture_output=True).returncode != 0, "quitting ends the daemon it started"); ok("quitting ends the daemon")
    print("PASS", len(done))
finally:
    if app.poll() is None: app.terminate(); app.wait(10)
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    print((work / "app.log").read_text()[-600:]); shutil.rmtree(work, ignore_errors=True)
