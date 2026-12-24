#!/usr/bin/env python3
"""Drives the built-in browser through the real `prospero browser` command and
MCP server, on an isolated daemon, while keys are typed into a terminal."""
import http.server, json, os, pathlib, shutil, signal, struct, subprocess, tempfile, threading, time, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent; release = mac.parent.parent / "target/release"
binary = os.environ.get("PROSPERO_RUST_BINARY", str(release / "prosperod-rs")); cli = os.environ.get("PROSPERO_CLI", str(release / "prospero"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-mac-"))); data = work / "daemon"; bridge = data / "browser-bridge.json"
shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
for tool in ("key", "press", "typist"):
    out = mac / f".build/{tool}"
    if not out.exists() or out.stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(out)], check=True)

PAGE = """<!doctype html><title>Demo</title><link rel=stylesheet href=/missing.css>
<h1>Dashboard</h1><p>Hello <b>there</b></p>
<form onsubmit="out.textContent='sent '+q.value+' '+event.isTrusted;return false"><label for=q>Search</label><input id=q autofocus></form><input type=password aria-label=Secret value=abc>
<select id=s aria-label=Colour onchange="out.textContent='colour '+value"><option value=r>Red<option value=g>Green</select>
<input type=checkbox id=c aria-label=Agree><button id=b onclick="out.textContent='clicked '+event.isTrusted">Go</button>
<button disabled>Off</button><div style="display:none"><button>Hidden</button></div><a href=/second>Second page</a>
<a id=pop href=/second target=_blank>Popup</a><button id=al onclick="alert('hi');out.textContent='after alert '+confirm('sure?')">Alert</button>
<div id=ce contenteditable aria-label=Note></div><div id=host></div><iframe src=/frame width=300 height=60></iframe>
<p id=out></p><button id=late onclick="setTimeout(()=>out.textContent='late text',400)">Late</button>
<div style="height:3000px"></div><button id=far onclick="out.textContent='far '+event.isTrusted">Far</button>
<img src=/missing.png><script>host.attachShadow({mode:'open'}).innerHTML='<button onclick="out.textContent=\\'shadow\\'">In shadow</button>';
console.log('hello',{a:1});console.error('bad thing');fetch('/missing-api');fetch('/api');setTimeout(()=>{throw new Error('boom')},0)</script>"""
class Site(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/hang": time.sleep(12); return
        pages = {"/": PAGE, "/second": "<title>Second</title><h1>Second</h1><button id=b onclick=\"document.title='pressed'\">Ok</button>", "/api": "{}",
            "/frame": "<button onclick=\"parent.out.textContent='frame '+event.isTrusted\">In frame</button>", "/strict": "<title>Strict</title><h1>Strict</h1>"}
        body = pages.get(self.path.split("?")[0]); self.send_response(200 if body is not None else 404); self.send_header("content-type", "text/html")
        if self.path == "/strict": self.send_header("content-security-policy", "default-src 'none'")
        body = (body or "missing").encode(); self.send_header("content-length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
site = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Site); port = site.server_address[1]; threading.Thread(target=site.serve_forever, daemon=True).start()
local = f"http://127.0.0.1:{port}"

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
# The size left by an earlier run must not decide what this one measures.
FRAME = ["-NSWindow Frame main", "120 100 1180 760 0 0 1470 923"]
def call(path, body=None):
    c = json.loads((data / "connection.json").read_text())
    r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
    with opener.open(r, timeout=20) as f: return json.loads(f.read() or b"null")
def until(test, what, seconds=10):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if test(): return
        except (OSError, ValueError, KeyError): pass
        time.sleep(.03)
    raise SystemExit(f"FAIL {what}")
session = None
digits = {"1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25, "0": 29, ".": 47}
def start(*args): return subprocess.Popen([cli, "browser", *args], env=dict(os.environ, PROSPERO_HOME=str(data), **({"PROSPERO_SESSION_ID": session} if session else {})), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
def finish(p, ok=True):
    text = p.communicate(timeout=80)[0]
    if ok and p.returncode: raise SystemExit(f"FAIL {p.args[2:]}: {text}")
    if not ok:
        assert p.returncode, f"{p.args[2:]} should fail: {text}"; return text
    return json.loads(text)
def b(*args): return finish(start(*args))
def fails(*args): return finish(start(*args), False)
def out(want):
    p = start("wait", "--text", want, "--timeout-ms", "4000"); text = p.communicate()[0]
    if p.returncode: raise SystemExit(f"FAIL expected {want!r} on the page\n{b('snapshot')['snapshot']}")
def ref(name): return next(l.split("[ref=")[1].split("]")[0] for l in b("snapshot")["snapshot"].splitlines() if json.dumps(name) in l and "StaticText" not in l)
def press(title): return subprocess.run([str(mac / ".build/press"), str(app.pid), title]).returncode == 0
def shot(name):
    if not shots: return
    ids = subprocess.run(["swift", "-e", f"import CoreGraphics\nfor w in CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as! [[String:Any]] where w[\"kCGWindowOwnerPID\"] as? Int == {app.pid} {{ print(w[\"kCGWindowNumber\"]!) }}"], capture_output=True, text=True).stdout.split()
    subprocess.run(["screencapture", "-x", "-o", "-l", ids[0], str(shots / f"{name}.png")])
def saved(): return json.loads((work / "desktop/native.json").read_text())
def ids(t): return [t["leaf"]["_0"]] if "leaf" in t else ids(t["split"]["_2"]) + ids(t["split"]["_3"])
def tabs(): w = saved()["windows"][0]; return [ids(t["tree"]) for t in w["groups"].get(w["workspace"], {"tabs": []})["tabs"]]
def key(code, mods=""): subprocess.run([str(mac / ".build/key"), str(app.pid), str(code), mods], check=True)
def drawn(path):
    """More than one colour: a blank picture is not a screenshot."""
    raw = subprocess.run(["sips", "-s", "format", "bmp", str(path), "--out", str(path) + ".bmp"], capture_output=True, check=True) and pathlib.Path(str(path) + ".bmp").read_bytes()
    return len(set(raw[200:])) > 20
def launch():
    global app
    app = subprocess.Popen([str(mac / ".build/ProsperoDev.app/Contents/MacOS/Prospero"), *FRAME], env=dict(os.environ, PROSPERO_RUST_HOME=str(work), PROSPERO_QUIET="1", PROSPERO_LANGUAGE="en"), stdout=open(work / "app.log", "a"), stderr=subprocess.STDOUT)
    until(lambda: json.loads(bridge.read_text())["pid"] == app.pid, "bridge file")
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); app = None; done = []
def ok(name): done.append(name); print("ok  ", name, flush=True)
try:
    until((data / "connection.json").exists, "daemon"); project = work / "project"; project.mkdir(); typed = work / "typed"
    session = call("/v1/terminals", {"title": "worker", "agent": "custom", "workspace": str(project), "size": {"cols": 80, "rows": 24},
        "command": f"echo ready; while read x; do echo \"$x\" >> {typed}; done"})["id"]
    launch(); until(lambda: tabs() == [[session]], "terminal tab"); time.sleep(1)
    r = b("open", local); page = r["tab"]["id"]; assert r["tab"]["title"] == "Demo", r
    until(lambda: tabs() == [[session, page]], "page beside its session"); time.sleep(.5); shot("browser-1")
    # The page has an autofocus field; the keyboard must still be in the terminal.
    key(18); key(36); until(lambda: typed.read_text() == "1\n", "keyboard stays in the terminal"); ok("open beside the session, keyboard stays in the terminal")

    text = b("snapshot")["snapshot"]; print(text)
    for want in ('heading [ref=e1] "Dashboard"', 'StaticText [ref=', 'textbox', '"Search"', 'value="•••"', 'combobox', 'value="Red"', 'option', 'button', '"Off" (disabled)', '"In shadow"', '"In frame"', 'link'): assert want in text, want
    assert '"Hidden"' not in text and "abc" not in text
    few = b("snapshot", "--interactive-only")["snapshot"]; assert "heading" not in few and '"Go"' in few; ok("snapshot")

    # Every action, while a user types in the terminal.
    typist = subprocess.Popen([str(mac / ".build/typist"), str(app.pid), "19"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        b("click", "--ref", ref("Go")); out("clicked true")
        b("click", "--selector", "#far"); out("far true")
        b("click", "--ref", ref("In shadow")); out("shadow")
        b("click", "--ref", ref("In frame")); out("frame true")
        b("click", "--ref", ref("Agree")); assert "(checked=true)" in b("snapshot")["snapshot"]
        b("type", "--selector", "#q", "--text", "你好 é a", "--submit"); out("sent 你好 é a true")
        b("type", "--selector", "#q", "--text", "new", "--clear", "--submit"); out("sent new true")
        b("type", "--selector", "#q", "--text", "er", "--submit"); out("sent newer true")
        b("type", "--selector", "#ce", "--text", "note"); assert 'value="note"' in b("snapshot")["snapshot"]
        b("type", "--selector", "#q", "--text", "", "--clear"); b("press", "x"); b("press", "Shift+y"); b("press", "ArrowLeft"); b("press", "z"); b("press", "Enter"); out("sent xzY true")
        b("press", "Meta+a"); b("press", "Backspace"); b("press", "k"); b("press", "Enter"); out("sent k true")
        for _ in range(3): b("press", "Tab")
        assert b("select", "--selector", "#s", "--value", "Green")["selected"] == "g"; out("colour g")
        b("click", "--selector", "#al"); out("after alert false")
        b("click", "--selector", "#late"); out("late text")
    finally: count = int(typist.communicate("\n")[0])
    key(36); until(lambda: typed.read_text().split("\n")[1:2] != [""], "typed line")
    line = typed.read_text().split("\n")[1]; assert line == "2" * count, f"typed {count}, terminal got {line!r}"
    ok(f"click, type, press, select, dialogs; {count} keys typed meanwhile all reached the terminal")

    b("scroll", "--dy", "700"); b("wait", "--ms", "300"); shot("browser-2")
    b("screenshot", "--output", str(work / "a.png")); png = (work / "a.png").read_bytes(); assert png[:4] == b"\x89PNG" and struct.unpack(">I", png[16:20])[0] > 200
    b("scroll", "--dy", "-9000"); b("wait", "--ms", "300"); b("screenshot", "--output", str(work / "a.png")); assert drawn(work / "a.png"), "blank screenshot"
    if shots: shutil.copy(work / "a.png", shots / "browser-page.png")
    ok("scroll, wait, screenshot")
    log = b("console"); texts = [e["text"] for e in log["entries"]]
    assert 'hello {"a":1}' in texts and any("boom" in t for t in texts) and any("dialog" in t for t in texts), texts
    assert all(e["level"] == "error" for e in b("console", "--level", "error")["entries"])
    net = {e["url"].replace(local, ""): e for e in b("network")["entries"]}; print({k: (v.get("status"), v.get("failed"), v["resourceType"]) for k, v in net.items()})
    assert net["/"]["status"] == 200 and net["/missing-api"]["status"] == 404 and net["/api"]["status"] == 200
    bad = {e["url"].replace(local, "") for e in b("network", "--errors-only")["entries"]}; assert {"/missing-api", "/missing.png", "/missing.css"} <= bad, bad; ok("console and network")

    # Scripts need a yes, even here. Typing cannot give it; the button can.
    p = start("eval", "1+1"); until(lambda: b("tabs")["state"].get("pendingApproval"), "approval"); key(36); key(49); time.sleep(.3); shot("browser-3")
    assert p.poll() is None and b("tabs")["state"]["pendingApproval"]["action"] == "eval"; until(lambda: press("Allow Once") or press("允许一次"), "allow"); assert finish(p)["value"] == 2
    p = start("eval", "document.title='hacked'"); until(lambda: press("Deny") or press("拒绝"), "deny"); assert "拒绝" in finish(p, False); assert b("tabs")["state"]["tabs"][0]["title"] == "Demo"
    p = start("eval", "1"); until(lambda: b("tabs")["state"].get("pendingApproval"), "approval"); p.kill(); p.wait(); until(lambda: not b("tabs")["state"].get("pendingApproval"), "a client that leaves withdraws its request")
    def ev(source):
        p = start("eval", source); until(lambda: press("Allow Once") or press("允许一次"), "allow"); return finish(p)["value"]
    b("open", local + "/strict")
    assert ev("Promise.resolve({a:[1,'x']})") == {"a": [1, "x"]}; assert ev("window.n=(window.n||0)+1; const z=5; z+window.n") == 6; assert ev("window.n") == 1, "ran once"
    assert ev("undefined") is None and ev("document.title // comment") == "Strict"
    p = start("eval", "nope.x"); until(lambda: press("Allow Once") or press("允许一次"), "allow"); assert "nope" in finish(p, False); ok("eval asks, runs once, awaits promises, works under a strict CSP")

    # Another site.
    address = next(filter(None, (subprocess.run(["ipconfig", "getifaddr", f"en{n}"], capture_output=True, text=True).stdout.strip() for n in range(8)))); lan = f"http://{address}:{port}"
    p = start("open", lan); until(lambda: press("Always Allow This Site") or press("始终允许此网站"), "trust"); r = finish(p); assert r["tab"]["title"] == "Demo", r
    b("click", "--selector", "#b"); out("clicked true"); p = start("eval", "1"); until(lambda: press("Deny") or press("拒绝"), "deny"); finish(p, False); ok("other sites ask once, scripts always")
    assert "http" in fails("open", "file:///etc/passwd"); assert "加载失败" in fails("open", "http://127.0.0.1:1/")
    b("open", local); b("snapshot"); b("open", local + "/second"); assert "snapshot" in fails("click", "--ref", "e1"); r = b("back"); b("wait", "--text", "Dashboard"); r = b("reload"); b("wait", "--text", "Dashboard"); ok("errors, stale handles, back, reload")

    # Pages in other tabs, never seen.
    b("click", "--selector", "#pop"); until(lambda: len(tabs()) == 2, "popup opens a tab"); pop = tabs()[1][0]; b("wait", "--tab", pop, "--text", "Second")
    assert b("tabs")["state"]["tabs"][-1]["visible"] is False; b("click", "--tab", pop, "--selector", "#b"); until(lambda: any(t["title"] == "pressed" for t in b("tabs")["state"]["tabs"]), "click in a hidden page")
    assert '"Ok"' in b("snapshot", "--tab", pop)["snapshot"]; b("screenshot", "--tab", pop, "--output", str(work / "b.png")); assert drawn(work / "b.png"), "blank screenshot of a hidden page"; ok("hidden page: click, snapshot, screenshot")

    # During a handoff the page is the user's: click it, type, get dialogs.
    b("open", local, "--tab", page); b("type", "--tab", page, "--selector", "#q", "--text", "", "--clear"); time.sleep(.6)
    p = start("handoff", "--reason", "Please sign in", "--tab", page); until(lambda: b("tabs")["state"].get("humanTakeover"), "handoff"); shot("browser-4")
    key(124, "co"); time.sleep(.3); key(digits["7"]); key(digits["8"])
    assert press(":Note for the agent, optional=signed in as a guest") or press(":给 Agent 的备注，可不填=signed in as a guest"), "the note"
    until(lambda: press("Done, Continue") or press("已完成，继续"), "continue"); back = finish(p); assert back["resumed"] and back["note"] == "signed in as a guest", back
    assert 'value="78"' in b("snapshot")["snapshot"], "typing during a handoff"
    # The same while an agent waits, for a yes or for the page.
    time.sleep(.6); key(123, "co"); time.sleep(.3); p = start("eval", "1"); until(lambda: b("tabs")["state"].get("pendingApproval"), "approval"); key(124, "co"); time.sleep(.3); key(digits["9"])
    until(lambda: press("Deny") or press("拒绝"), "deny"); finish(p, False); assert 'value="789"' in b("snapshot")["snapshot"], "typing during an approval"
    time.sleep(.6); key(123, "co"); time.sleep(.3); p = start("wait", "--ms", "1500"); time.sleep(.4); key(124, "co"); time.sleep(.3); key(digits["6"]); finish(p)
    assert 'value="7896"' in b("snapshot")["snapshot"], "typing during a wait"; time.sleep(.6); key(123, "co"); ok("handoff, approval and wait leave the page to the user")

    # A page that never answers: approval must look at the document that is
    # still there, and a client that gives up must not hold up the next one.
    other = http.server.ThreadingHTTPServer(("0.0.0.0", 0), Site); threading.Thread(target=other.serve_forever, daemon=True).start(); lan = f"http://{address}:{other.server_address[1]}"
    p = start("open", lan); until(lambda: press("Allow Once") or press("允许一次"), "allow"); finish(p)
    p = start("open", local + "/hang"); time.sleep(.8); p.kill(); p.wait(); began = time.time()
    p = start("click", "--selector", "#b"); until(lambda: b("tabs")["state"].get("pendingApproval") or p.poll() is not None, "answer", 20); waited = time.time() - began
    assert p.poll() is None, "clicked the old site without asking"; assert b("tabs")["state"]["pendingApproval"]["host"] == lan[7:]; assert waited < 3, f"queue held for {waited:.1f} s"
    until(lambda: press("Deny") or press("拒绝"), "deny"); finish(p, False); b("open", local); ok("approval names the document on screen; a cancelled load frees the queue")

    # MCP, as Claude and Codex use it.
    mcp = subprocess.Popen([cli, "mcp", "browser"], env=dict(os.environ, PROSPERO_HOME=str(data), PROSPERO_SESSION_ID=session), stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    def rpc(n, method, params={}): mcp.stdin.write(json.dumps({"jsonrpc": "2.0", "id": n, "method": method, "params": params}) + "\n"); mcp.stdin.flush(); return json.loads(mcp.stdout.readline())["result"]
    rpc(1, "initialize"); assert len(rpc(2, "tools/list")["tools"]) == 17
    r = rpc(3, "tools/call", {"name": "browser_snapshot", "arguments": {"tabId": page}}); assert "Dashboard" in r["content"][0]["text"], r
    assert rpc(4, "tools/call", {"name": "browser_screenshot", "arguments": {"tabId": page}})["content"][0]["type"] == "image"; mcp.stdin.close(); mcp.wait(5); ok("MCP")

    # The user's side: a page of their own, typing an address, closing it.
    before = call("/v1/sessions/summary")["active"]; key(11, "cs"); until(lambda: any(t[0].startswith("browser:") and t[0] not in (page, pop) for t in tabs()), "new page"); time.sleep(.4)
    # Digits only: letters would go to the input method of whoever runs this.
    for c in "127.0.0.1": key(digits[c])
    key(41, "s")
    for c in str(port): key(digits[c])
    time.sleep(.2); shot("browser-address")
    key(36); until(lambda: len(b("tabs")["state"]["tabs"]) == 3 and any(t["id"] not in (page, pop) and t["title"] == "Demo" for t in b("tabs")["state"]["tabs"]), "typed address"); time.sleep(.3); shot("browser-5")
    key(13, "c"); until(lambda: len(b("tabs")["state"]["tabs"]) == 2, "⌘W closes the page"); assert call("/v1/sessions/summary")["active"] == before
    ok("address field and ⌘W")
    b("close-tab", "--tab", pop); until(lambda: tabs() == [[session, page]], "close-tab")
    time.sleep(.6); app.kill(); app.wait(10); assert bridge.exists() and "已退出" in fails("tabs"); launch(); until(lambda: tabs() == [[session, page]], "layout after a crash")
    key(12, "c"); app.wait(10); assert not bridge.exists() and "未运行" in fails("tabs"); ok("bridge file after a crash and after ⌘Q")
    launch(); until(lambda: tabs() == [[session, page]], "layout after restart"); until(lambda: b("tabs")["state"]["tabs"][0]["title"] == "Demo", "page restored"); ok("pages return after a restart")
    print("PASS", len(done))
finally:
    if app and app.poll() is None: app.terminate(); app.wait(10)
    try: call("/v1/shutdown", {})
    except Exception: pass
    try: daemon.wait(5)
    except subprocess.TimeoutExpired: daemon.terminate()
    for pid in subprocess.run(["pgrep", "-f", str(work)], capture_output=True, text=True).stdout.split():
        try: os.kill(int(pid), signal.SIGTERM)
        except ProcessLookupError: pass
    if (work / "app.log").exists(): print((work / "app.log").read_text()[-1500:])
    shutil.rmtree(work, ignore_errors=True)
