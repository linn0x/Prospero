#!/usr/bin/env python3
"""paircode.py <daemon folder>: a new pairing code of the test daemon, for 127.0.0.1."""
import base64, json, pathlib, sys, urllib.request
root = pathlib.Path(sys.argv[1]); link = json.loads((root / "daemon/connection.json").read_text())
request = urllib.request.Request(link["baseUrl"] + "/v1/pairings", json.dumps({"name": "phone", "allowShell": True, "allowOrchestration": True}).encode(), {"Authorization": "Bearer " + link["token"], "Content-Type": "application/json"})
code = json.loads(urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=10).read())
code = code.get("uri") or code.get("qr") or next(v for v in code.values() if isinstance(v, str) and v.startswith("prospero://"))
head, body = code.split("d="); value = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4))); value["addrs"] = ["127.0.0.1"]; value["name"] = "Studio"
print(head + "d=" + base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("="))
