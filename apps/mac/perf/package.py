#!/usr/bin/env python3
"""A packaged app, as Finder opens it: with the daemon in it and a bare PATH.
package.py <Prospero.app> [old daemon]. The app is built with
APP_ID=ai.prospero.desktop.smoke so that it shares nothing with the installed one.
With the daemon of an earlier version, also that its sessions go on in this one.
Only the last step reads the screen; it is left out while the Mac is locked."""
import base64, json, os, pathlib, plistlib, shutil, signal, subprocess, sys, time
bundle = pathlib.Path(sys.argv[1]).resolve(); assert plistlib.loads((bundle / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"].endswith(".smoke"), "not a test copy"
os.environ["PROSPERO_APP"] = str(bundle)
from ui import App, here
runtime = bundle / "Contents/Resources/runtime"; BARE = "/usr/bin:/bin:/usr/sbin:/sbin"
locked = b"CGSSessionScreenIsLocked</key>\n\t\t\t<true/>" in subprocess.run(["ioreg", "-n", "Root", "-d1", "-a"], capture_output=True).stdout
class Packaged(App):
    before = None
    def launch(self):
        self.env.pop("PROSPERO_APP_DAEMON", None); self.env.update(PATH=BARE, SHELL="/bin/zsh"); tools = self.home / "my-tools"
        self.env.pop("PROSPERO_CLAUDE_BIN", None)  # Find our fake through the login shell.
        if not tools.exists():
            tools.mkdir(); shutil.copy(here / "fake-claude.py", tools / "claude"); (tools / "claude").chmod(0o755); (self.home / ".zprofile").write_text('export PATH="$HOME/my-tools:$PATH"\n')
            if self.before: self.before(self)
        super().launch()
    def serving(self): return subprocess.run(["ps", "-ww", "-o", "command=", "-p", str(json.loads((self.data / "connection.json").read_text())["pid"])], capture_output=True, text=True).stdout.split(" serve ")[0].strip()
    def bundled(self): return os.path.realpath(self.serving()) == str(runtime / "prosperod-rs")
    def shell(self, **more): return self.call("/v1/terminals", {"title": "t", "agent": "shell", "workspace": str(self.project), "size": {"cols": 80, "rows": 24}, **more})["id"]
    def enter(self, id, line):
        self.call(f"/v1/terminals/{id}/input", {"dataB64": base64.b64encode((line + "\r").encode()).decode()})
with Packaged() as a:
    assert a.bundled(), a.serving(); a.ok("its own daemon")
    shell = a.shell(); a.until(lambda: a.call("/v1/sessions/" + shell)["status"] == "running", "a terminal"); a.ok("a terminal")
    chat = a.call("/v1/agent-sessions", {"agent": "claude", "title": "c", "workspace": str(a.project), "approvalPolicy": "strict", "autoApprove": False})["id"]
    a.call(f"/v1/agent-sessions/{chat}/send", {"text": "short please", "delivery": None, "attachments": []}); a.until(lambda: a.call(f"/v1/sessions/{chat}/timeline?limit=20")["items"][-1]["body"]["kind"] == "turn_end", "an answer", 20); a.ok("agents of the login shell")
    for tool in ("prospero", "prospero-execution-host", "prospero-budget-host"): assert subprocess.run([runtime / tool, "--version"], capture_output=True, stdin=subprocess.DEVNULL).returncode >= 0, tool  # one has no --version; a bad signature would kill it
    a.ok("the other tools"); subprocess.run(["codesign", "--verify", "--deep", "--strict", bundle], check=True); a.ok("still sealed"); total = len(a.done)
for running in (False, True) if len(sys.argv) > 2 else ():
    made = {}
    def before(a):
        log = open(a.work / "old.log", "w")
        old = made["old"] = subprocess.Popen([sys.argv[2], "serve", "--data-dir", str(a.data), "--remote-ws"], env={**a.env, "PATH": f"{a.home}/my-tools:{BARE}"}, stdout=log, stderr=log, stdin=subprocess.DEVNULL)
        end = time.time() + 20
        while True:
            try: a.call("/v1/health"); break
            except (OSError, ValueError):
                if time.time() > end: raise
                time.sleep(.1)
        made["shell"] = a.shell(); a.enter(made["shell"], "KEPT=yes; (while sleep .2; do date +%s > tick; done) &"); time.sleep(1)

        if not running: a.call("/v1/shutdown", {}); old.wait(20)
    class Upgraded(Packaged): pass
    Upgraded.before = staticmethod(before)
    with Upgraded() as a:
        try:
            if running:
                assert not a.bundled()
                if locked: print("skip offers the newer daemon: the Mac is locked"); continue
                a.press(a.T("Restart Service", "重启服务"))
            a.until(a.bundled, "the daemon of the new app", 30)
            a.until(lambda: a.call("/v1/sessions/" + made["shell"])["status"] == "running", "the terminal goes on", 30)
            now = time.time(); a.until(lambda: int((a.project / "tick").read_text()) > now + 1, "its programs go on", 20)
            # The app holds the keyboard of a terminal it shows, so only it can type.
            if not locked: a.type("echo $KEPT > kept.txt"); a.until(lambda: (a.project / "kept.txt").read_text() == "yes\n", "the same shell")
            a.call("/v1/bots/work"); a.ok("goes on after an update" + (", asked" if running else "")); total += 1
        finally:
            if made["old"].poll() is None: made["old"].send_signal(signal.SIGTERM)
print("all", total, "passed")
