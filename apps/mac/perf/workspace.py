#!/usr/bin/env python3
"""Opens the native workspace on an isolated daemon and drives it with real key
events. Set SHOTS to a folder to keep screenshots."""
import json, os, pathlib, shutil, signal, subprocess, tempfile, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"; log = work / "app.log"
shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
for tool in ("key", "hold", "screen"):
    if not (mac / f".build/{tool}").exists(): subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(mac / f".build/{tool}")], check=True)
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
# The size left by an earlier run must not decide what this one measures.
FRAME = ["-NSWindow Frame main", "120 100 1180 760 0 0 1470 923"]
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(),
        {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def front(): return subprocess.run(["lsappinfo", "info", "-only", "name", subprocess.run(["lsappinfo", "front"], capture_output=True, text=True).stdout.strip()], capture_output=True, text=True).stdout.strip()
def until(test, what, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        if test(): return True
        time.sleep(.03)
    raise SystemExit(f"FRONT {front()}\nFAIL {what}\nlayout {json.dumps(layout())}\nscreen {screen() if app else None}\n{log.read_text() if log.exists() else ''}")
def key(code, mods=""): subprocess.run([str(mac / ".build/key"), str(app.pid), str(code), mods], check=True); time.sleep(.12)
def hold(code, mods, n): subprocess.run([str(mac / ".build/hold"), str(app.pid), str(code), mods, str(n)], check=True); time.sleep(.2)
def layout():
    try: return json.loads((work / "desktop/native.json").read_text())["windows"][0]
    except Exception: return {}
def group():
    groups = layout().get("groups", {}); return groups.get(layout().get("workspace"), {"tabs": []})
def ids(tree): return [tree["leaf"]["_0"]] if "leaf" in tree else ids(tree["split"]["_2"]) + ids(tree["split"]["_3"])
def tabs(): return [ids(t["tree"]) for t in group()["tabs"]]
def current():
    g = group(); return next((t["focused"] for t in g["tabs"] if t["id"] == g.get("selected")), None)
def active(): return call("/v1/sessions/summary")["active"]
def shot(name):
    if not shots: return
    windows = subprocess.run(["swift", "-e", f"import CoreGraphics\nfor w in CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as! [[String:Any]] where w[\"kCGWindowOwnerPID\"] as? Int == {app.pid} {{ print(w[\"kCGWindowNumber\"]!) }}"], capture_output=True, text=True).stdout.split()
    for index, window in enumerate(windows): subprocess.run(["screencapture", "-x", "-o", "-l", window, str(shots / f"{name}-{index}.png")])
def screen():
    text = subprocess.run([str(mac / ".build/screen"), str(app.pid)], capture_output=True, text=True).stdout
    return [line.rstrip() for line in text.rstrip().split("\n")]
def stop_hosts():
    # The terminal host outlives its daemon by design. This one is ours alone.
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); app = None; done = []
try:
    until((data / "connection.json").exists, "daemon")
    for name in ("website", "backend"): (work / name).mkdir()
    def session(title, project):
        out = work / f"typed-{title}"
        return call("/v1/terminals", {"title": title, "agent": "custom", "workspace": str(work / project), "size": {"cols": 80, "rows": 24},
            "command": f"echo '{title} is ready'; while read x; do echo \"$x\" >> {out}; echo \"got $x\"; done"})["id"]
    a, b, c = session("111", "website"), session("222", "website"), session("333", "backend")
    app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), *FRAME], stdout=open(log, "w"), stderr=subprocess.STDOUT,
        env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en", HOME=os.environ["HOME"]))
    until(lambda: sum(len(g["tabs"]) for g in layout().get("groups", {}).values()) == 3, "tabs from the daemon"); done.append("restore tabs")
    time.sleep(.5); shot("1-start")
    # Open quickly: ⌘P, "111", Return; the terminal has the keyboard at once.
    key(35, "cs"); time.sleep(.2); shot("2-palette")
    for code in (18, 18, 18): key(code)
    key(36); until(lambda: current() == a, "quick open"); time.sleep(.6)
    key(18); key(36); until(lambda: (work / "typed-111").exists() and (work / "typed-111").read_text() == "1\n", "typing after quick open"); done.append("quick open and type")
    shot("3-alpha")
    key(30, "cs"); until(lambda: current() == b, "next tab"); key(19); key(36)
    until(lambda: (work / "typed-222").exists() and (work / "typed-222").read_text() == "2\n", "typing after tab switch"); until(lambda: screen() == ["222 is ready", "2", "got 2"], f"screen after attach") ; done.append("switch tab and type, screen is exact")
    # Splits create one shell each, even when the shortcut is held.
    before = active(); hold(2, "c", 8); until(lambda: any(len(t) == 2 for t in tabs()), "split"); time.sleep(.6)
    assert active() == before + 1, f"held split made {active() - before} sessions"
    key(2, "cs"); until(lambda: any(len(t) == 3 for t in tabs()), "second split"); time.sleep(1); shot("4-split"); done.append("splits, held key makes one")
    split = next(t for t in tabs() if len(t) == 3); assert current() == split[2], (current(), split)
    key(123, "co"); until(lambda: current() == split[0], "focus left pane"); key(20); key(36)
    until(lambda: (work / "typed-222").read_text() == "2\n3\n", "typing after pane focus"); done.append("move between panes")
    # ⌘K then Escape gives the keyboard back.
    key(40, "c"); time.sleep(.2); key(53); time.sleep(.2); key(21); key(36)
    until(lambda: (work / "typed-222").read_text() == "2\n3\n4\n", "typing after the palette closed"); done.append("focus returns from the palette")
    key(11, "c"); time.sleep(.4); shot("5-no-sidebar"); key(23); key(36); key(11, "c")
    until(lambda: (work / "typed-222").read_text() == "2\n3\n4\n5\n", "typing without sidebar"); until(lambda: screen() == ["222 is ready"] + [x for n in "2345" for x in (n, "got " + n)], "screen after resizes"); done.append("focus and screen survive resizes")
    # Closing a pane closes only the view, one per press.
    count, running = sum(map(len, tabs())), active(); hold(13, "c", 8); until(lambda: sum(map(len, tabs())) == count - 1, "close pane"); time.sleep(.4)
    assert sum(map(len, tabs())) == count - 1 and active() == running; done.append("held close closes one pane, session keeps running")
    shared = {t["workspace"]: t["openSessionIds"] for t in call("/v1/workspaces/tabs")["items"]}[str(work / "website")]
    until(lambda: sorted({t["workspace"]: t["openSessionIds"] for t in call("/v1/workspaces/tabs")["items"]}[str(work / "website")]) == sorted(sum(tabs(), [])), "tabs reach the daemon")
    call("/v1/workspaces/tabs", {"workspace": str(work / "website"), "openSessionIds": sorted(set(sum(tabs(), [])) | {b}), "activeSessionId": b})
    until(lambda: b in sum(tabs(), []), "a tab opened on the phone"); done.append("tabs sync both ways")
    key(45, "c"); time.sleep(1); shot("6-new-session"); key(53); time.sleep(.3)
    saved = tabs(); app.terminate(); app.wait(10)
    app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), *FRAME], stdout=open(log, "a"), stderr=subprocess.STDOUT, env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en"))
    time.sleep(2); assert tabs() == saved, (tabs(), saved); shot("7-relaunch"); done.append("layout survives relaunch")
    assert app.poll() is None, "app ended"
    print("PASS", json.dumps(done, ensure_ascii=False)); print(log.read_text()[-500:])
except BaseException: print("DONE", done); raise
finally:
    if app and app.poll() is None: shot("end"); app.terminate(); app.wait(10)
    try: call("/v1/shutdown", {})
    except Exception: pass
    try: daemon.wait(5)
    except subprocess.TimeoutExpired: daemon.terminate()
    stop_hosts()
    shutil.rmtree(work, ignore_errors=True)
