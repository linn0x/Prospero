#!/usr/bin/env python3
"""A packaged app starts the daemon that is in it. Nothing on screen is read, so
it also works while the Mac is locked. package.py <Prospero.app>, built with
APP_ID=ai.prospero.desktop.smoke so that it shares nothing with the installed one."""
import os, pathlib, plistlib, subprocess, sys
bundle = pathlib.Path(sys.argv[1]).resolve(); assert plistlib.loads((bundle / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"].endswith(".smoke"), "not a test copy"
os.environ["PROSPERO_APP"] = str(bundle)
from ui import App
class Packaged(App):
    def launch(self): self.env.pop("PROSPERO_APP_DAEMON", None); super().launch()
with Packaged() as a:
    runtime = bundle / "Contents/Resources/runtime"; import json
    pid = json.loads((a.data / "connection.json").read_text())["pid"]
    runs = subprocess.run(["ps", "-ww", "-o", "command=", "-p", str(pid)], capture_output=True, text=True).stdout.strip(); assert os.path.realpath(runs.split(" serve ")[0]) == str(runtime / "prosperod-rs"), runs; a.ok("its own daemon")
    shell = a.call("/v1/terminals", {"title": "t", "agent": "shell", "workspace": str(a.project), "size": {"cols": 80, "rows": 24}}); a.until(lambda: a.call("/v1/sessions/" + shell["id"])["status"] == "running", "a terminal"); a.ok("a terminal")
    for tool in ("prospero", "prospero-execution-host", "prospero-budget-host"): assert subprocess.run([runtime / tool, "--version"], capture_output=True, stdin=subprocess.DEVNULL).returncode >= 0, tool  # one has no --version; a bad signature would kill it
    a.ok("the other tools"); subprocess.run(["codesign", "--verify", "--deep", "--strict", bundle], check=True); a.ok("still sealed")
    print("all", len(a.done), "passed")
