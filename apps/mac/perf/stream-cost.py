#!/usr/bin/env python3
"""What one long streamed answer (50,000 characters in 3,300 pieces) costs the
daemon while the app shows it: processor time, bytes written, and what a
listener gets. The text comes as it arrives; the store is written about once a
second. No window."""
import json, os, pathlib, shutil, subprocess, tempfile, threading, time, urllib.request
here = pathlib.Path(__file__).resolve().parent
binary = os.environ.get("PROSPERO_RUST_BINARY", str(here.parent.parent.parent / "target/release/prosperod-rs"))
work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="prospero-cost-"))); data = work / "daemon"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
def request(path, body=None, **more):
    c = json.loads((data / "connection.json").read_text())
    return urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json", **more})
def call(path, body=None):
    with opener.open(request(path, body), timeout=20) as f: return json.loads(f.read() or b"null")
def cpu():
    t = subprocess.run(["ps", "-o", "time=", "-p", str(daemon.pid)], capture_output=True, text=True).stdout.strip().split(":"); return sum(float(x) * 60 ** i for i, x in enumerate(reversed(t)))
def written():
    return sum(f.stat().st_size for f in data.rglob("*") if f.is_file())
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data)], env=dict(os.environ, PROSPERO_CLAUDE_BIN=str(here / "fake-claude.py")), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    for _ in range(200):
        if (data / "connection.json").exists(): break
        time.sleep(.05)
    project = work / "p"; project.mkdir()
    s = call("/v1/agent-sessions", {"agent": "claude", "title": "cost", "workspace": str(project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    seen = {"live": 0, "liveBytes": 0, "stored": 0, "bytes": 0}
    def listen():
        # As the app listens: it takes the text as it arrives.
        try:
            with opener.open(request(f"/v1/events/stream?scope=timeline:{s}&afterSeq=0", **{"prospero-live": "1"}), timeout=60) as f:
                kind = b""
                for line in f:
                    seen["bytes"] += len(line)
                    if line.startswith(b"event:"): kind = line[6:].strip()
                    elif line.startswith(b"data:") and kind == b"live": seen["live"] += 1; seen["liveBytes"] += len(json.loads(line[5:])["text"].encode())
                    elif line.startswith(b"data:"): seen["stored"] += 1
        except Exception as e: seen["error"] = repr(e)
    threading.Thread(target=listen, daemon=True).start(); time.sleep(.5)
    before, size, began = cpu(), written(), time.time(); peak = size
    call(f"/v1/agent-sessions/{s}/send", {"text": "flood", "delivery": None, "attachments": []})
    while time.time() - began < 80:
        time.sleep(.2); peak = max(peak, written())
        items = call(f"/v1/sessions/{s}/timeline?limit=5")["items"]
        if items and items[-1]["body"]["kind"] == "turn_end": break
    else: raise SystemExit("FAIL did not finish")
    took = time.time() - began
    # It is longer than one part of the store holds; it ended well all the same, and all of it is kept.
    answer = next(i for i in reversed(items) if i["body"]["kind"] == "message")
    if items[-1]["body"]["finish"] != "completed" or answer["bytes"] < 70_000: raise SystemExit(f"FAIL the answer ended {items[-1]['body']['finish']} with {answer['bytes']} bytes kept")
    if answer["generation"] != 1: raise SystemExit(f"FAIL the answer was rewritten {answer['generation'] - 1} times while it grew")
    time.sleep(.3)
    if seen["liveBytes"] < answer["bytes"] * .9: raise SystemExit(f"FAIL only {seen['liveBytes']} of {answer['bytes']} bytes came as they arrived")
    if seen["stored"] > 3 * took + 20: raise SystemExit(f"FAIL the store was written {seen['stored']} times in {took:.0f} s while the text came by itself")
    print(json.dumps({"seconds": round(took, 1), "daemonCpuPercent": round(100 * (cpu() - before) / took, 1), "filesGrewKB": (peak - size) // 1024, "revision": max(i.get("revision", 0) for i in items), "answerBytes": answer["bytes"], **seen}))
finally:
    try: call("/v1/shutdown", {})
    except Exception: pass
    try: daemon.wait(8)
    except subprocess.TimeoutExpired: daemon.terminate()
    shutil.rmtree(work, ignore_errors=True)
