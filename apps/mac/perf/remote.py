#!/usr/bin/env python3
"""Another computer: pairing, folders, terminals, a lost connection, a restart.
The other computer is a second daemon with data of its own. Needs no focus.
remote.py [dark|light] [zh|en]"""
import json, os, pathlib, signal, socket, subprocess, sys, tempfile, time, urllib.request
from ui import App, opener
theme, language = (sys.argv[1:] + ["dark", "zh"][len(sys.argv) - 1:])[:2]
class Other:
    def __init__(self, folder):
        self.home = folder / "home"; self.data = folder / "daemon"; self.folder = folder
        for path in ("home/projects/api/src", "home/projects/web", "home/.config", "daemon"): (folder / path).mkdir(parents=True)
        with socket.socket() as free: free.bind(("127.0.0.1", 0)); self.port = free.getsockname()[1]
        (self.data / "config.json").write_text(json.dumps({"port": self.port, "bind": "127.0.0.1"})); self.data.chmod(0o700)
        self.start()
    def start(self):
        binary = os.environ.get("PROSPERO_RUST_BINARY", str(pathlib.Path(__file__).resolve().parents[3] / "target/release/prosperod-rs"))
        self.process = subprocess.Popen([binary, "serve", "--data-dir", str(self.data), "--remote-ws"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            env={"HOME": str(self.home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "SHELL": "/bin/sh", "TMPDIR": tempfile.gettempdir(), "PROSPERO_RUST_HOME": str(self.folder)})
        for _ in range(200):
            try: self.call("/v1/health"); return
            except OSError: time.sleep(.05)
        raise SystemExit("FAIL the other daemon")
    def stop(self): self.process.terminate(); self.process.wait()
    def call(self, path, body=None):
        c = json.loads((self.data / "connection.json").read_text())
        r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"})
        with opener.open(r, timeout=10) as f: return json.loads(f.read() or b"null")
    def pair(self, relay=None):
        import base64
        code = self.call("/v1/pairings", {"name": "test", "allowShell": True, "allowOrchestration": False}); code = code.get("uri") or code.get("qr") or next(v for v in code.values() if isinstance(v, str) and v.startswith("prospero://"))
        head, data = code.split("d="); value = json.loads(base64.urlsafe_b64decode(data + "=" * (-len(data) % 4))); value["addrs"] = ["127.0.0.1"]; value["name"] = "Studio"
        if relay: value["addrs"] = []; value["relay"] = {"v": 1, "url": f"ws://127.0.0.1:{relay[0]}", "routeId": "r" * 43, "deviceId": "device-0123456789", "token": relay[1]}
        return head + "d=" + base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")
    def terminals(self): return [s for s in self.call("/v1/sessions?limit=50")["items"] if s["lifecycle"] != "archived" and s["status"] not in ("completed", "failed", "cancelled")]

vault = pathlib.Path(tempfile.mkdtemp(prefix="prospero-vault-")) / "hosts"
with App(theme, language, env={"PROSPERO_REMOTE_VAULT": str(vault)}) as a:
    T = a.T; other = Other(a.work / "other")
    computers = T("Computers", "远程电脑")
    try:
        a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(computers); a.sees(T("No computers yet.", "还没有远程电脑。")); a.shot("empty")
        a.press(T("Add Computer", "添加电脑")); a.fill(T("Pairing code", "配对串"), "https://example.com"); a.sees(T("This is not a pairing code", "这不是配对串")); a.shot("bad-code")
        code = other.pair(); a.fill(T("Pairing code", "配对串"), code); a.sees(T("Choose a folder", "选择要添加到侧栏的文件夹")); a.offers("projects"); assert ".config" not in a.buttons(); a.shot("folders")
        assert code.split("d=")[1] not in a.texts() and code not in (a.work / "desktop/native.json").read_text(), "the code is shown or stored in the open"
        a.press("projects"); a.offers("api", "web"); a.fill(T("Filter folders", "筛选文件夹"), "ap", enter=False); a.until(lambda: "web" not in a.buttons().split("\n"), "a filtered list")
        a.press("api"); a.offers("src"); a.press(T("Enclosing folder", "上一级")); a.offers("web"); a.press("api"); a.offers("src"); a.ok("pair and browse")

        a.press(T("Add This Folder", "添加当前文件夹")); a.until(lambda: len(other.terminals()) == 1, "a terminal over there"); assert other.terminals()[0]["workspace"].endswith("/projects/api")
        a.sees("api"); a.until(lambda: "$ " in a.texts() or "sh-" in a.texts() or "# " in a.texts(), "its prompt"); a.shot("terminal"); a.ok("open a folder")
        a.type("pwd; echo re$((40+2))mote"); a.sees("re42mote", "/projects/api"); a.ok("type")

        a.type("sleep 2; echo mis$((1+1))sed"); a.sees("mis$((1+1))sed"); other.stop(); a.sees(T("Reconnecting…", "正在重新连接…")); a.shot("away"); time.sleep(1); other.start(); a.sees("mis2sed", seconds=25); a.gone(T("Reconnecting…", "正在重新连接…"))
        a.type("echo ag$((1+2))ain"); a.sees("ag3ain"); a.ok("lost connection")

        a.app.terminate(); a.app.wait(10); a.launch(); a.until(lambda: "ag3ain" in a.texts(), "the terminal after a restart", 25); a.type("echo th$((3+3))ere"); a.sees("th6ere"); a.shot("restarted"); a.ok("restart")

        a.press(T("Settings (⌘,)", "设置 (⌘,)")); a.press(computers); a.offers(T("Remove Studio", "移除 Studio")); a.sees(T("Connected", "已连接")); a.shot("computers")
        a.press(T("Disconnect", "断开")); a.sees(T("Not connected", "未连接")); a.press(T("Connect", "连接")); a.sees(T("Connected", "已连接")); a.ok("disconnect and connect")
        gone = T("Remove api from the list", "从列表移除 api"); a.press(gone); a.sees(T("Only the entry on this Mac goes", "只移除这台 Mac 上的入口")); a.shot("remove-folder"); a.press(T("Cancel", "取消")); a.offers(gone); assert len(a.prefs()["remoteWorkspaces"]) == 1, "Cancel keeps it"
        a.press(gone); a.press(T("Remove", "移除")); a.until(lambda: a.prefs()["remoteWorkspaces"] == [], "the folder is off the list"); a.offers(T("Remove Studio", "移除 Studio")); assert len(other.terminals()) == 1, "its session goes on over there"; a.ok("remove a folder")
        device = other.call("/v1/devices")["items"][0]["id"]
        r = json.loads((other.data / "connection.json").read_text()); q = urllib.request.Request(r["baseUrl"] + "/v1/devices/" + device, None, {"authorization": "Bearer " + r["token"]}, method="DELETE"); opener.open(q, timeout=10).read()
        a.sees(T("The pairing was revoked", "配对已失效")); a.shot("revoked"); a.ok("revoked")
        a.press(T("Remove Studio", "移除 Studio")); a.press(T("Remove", "移除")); a.sees(T("No computers yet.", "还没有远程电脑。")); a.until(lambda: a.prefs()["remoteWorkspaces"] == [], "no folders left"); assert "Studio" not in vault.read_text(); a.ok("remove")

        with socket.socket() as free: free.bind(("127.0.0.1", 0)); port = free.getsockname()[1]
        relay = subprocess.Popen(["node", str(pathlib.Path(__file__).with_name("fake-relay.mjs")), str(port), f"ws://127.0.0.1:{other.port}/ws"])
        def through(token): a.press(T("Add Computer", "添加电脑")); a.fill(T("Pairing code", "配对串"), other.pair((port, token)), enter=False); a.press(T("Add", "添加"))
        try:
            time.sleep(.5); through("relay-token-wrong-one"); a.sees(T("The relay refused", "中继拒绝了")); a.press(T("Back to Computers", "返回远程电脑"))
            through("relay-token-0123456789"); a.offers("projects"); a.press(T("Back to Computers", "返回远程电脑")); a.sees(T("Connected through a relay", "已连接（中继）")); a.shot("relay"); a.ok("relay")
        finally: relay.terminate()
        print("all", len(a.done), "passed")
    finally:
        other.stop()
        import shutil; shutil.rmtree(vault.parent)
