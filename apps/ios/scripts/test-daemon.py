#!/usr/bin/env python3
"""An isolated daemon for the phone app: own data, fake agent, a sample project.
phone-daemon.py <folder> : starts it, writes <folder>/code (a pairing code) and waits."""
import json, os, pathlib, random, shutil, signal, subprocess, sys, time, urllib.request
root = pathlib.Path(sys.argv[1]).resolve(); shutil.rmtree(root, ignore_errors=True)
data, home, work = root / "daemon", root / "home", root / "home/projects/webshop"
for p in (data, work / "src", home / "projects/notes"): p.mkdir(parents=True)
os.chmod(data, 0o700)
(work / "README.md").write_text("# Webshop\n\nA small shop.\n\n- cart\n- checkout\n")
(work / "src/login.ts").write_text("export function redirectAfterLogin(next: string) {\n  return next.startsWith('/') ? next : '/';\n}\n")
(work / "src/cart.ts").write_text("export const total = (items: number[]) => items.reduce((a, b) => a + b, 0);\n")
env = {"HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/zsh", "PROSPERO_RUST_HOME": str(root), "TMPDIR": os.environ.get("TMPDIR", "/tmp"),
       "PROSPERO_CLAUDE_BIN": str(pathlib.Path.home() / "Documents/Prospero/apps/mac/perf/fake-claude.py")}
subprocess.run(["git", "-c", "init.defaultBranch=main", "init", "-q"], cwd=work, env=env)
subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "add", "-A"], cwd=work, env=env)
subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "-qm", "first"], cwd=work, env=env)
(work / "src/cart.ts").write_text("export const total = (items: number[]) => items.reduce((sum, price) => sum + price, 0);\nexport const empty = (items: number[]) => items.length === 0;\n")
(work / "notes.txt").write_text("todo\n")
port = random.randrange(20000, 40000)
(data / "config.json").write_text(json.dumps({"port": port, "bind": "127.0.0.1"}))
binary = os.environ.get("PROSPERO_RUST_BINARY", str(pathlib.Path.home() / "Documents/Prospero/target/release/prosperod-rs"))
daemon = subprocess.Popen([binary, "serve", "--data-dir", str(data), "--remote-ws"], env=env, stdout=subprocess.DEVNULL, stderr=open(root / "daemon.log", "w"))
signal.signal(signal.SIGTERM, lambda *_: (daemon.terminate(), sys.exit(0)))
def call(path, body=None):
    link = json.loads((data / "connection.json").read_text())
    request = urllib.request.Request(link["baseUrl"] + path, data=None if body is None else json.dumps(body).encode(), headers={"Authorization": "Bearer " + link["token"], "Content-Type": "application/json"})
    return json.loads(urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=10).read() or b"{}")
for _ in range(100):
    try: call("/v1/health"); break
    except Exception: time.sleep(0.1)
code = call("/v1/pairings", {"name": "phone", "allowShell": True, "allowOrchestration": True})
code = code.get("uri") or code.get("qr") or next(v for v in code.values() if isinstance(v, str) and v.startswith("prospero://"))
import base64
head, body = code.split("d="); value = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4))); value["addrs"] = ["127.0.0.1"]; value["name"] = "Studio"
code = head + "d=" + base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")
(root / "code").write_text(code); (root / "work").write_text(str(work))
print("ready", port, flush=True)
daemon.wait()
