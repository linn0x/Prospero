"""The app under test, driven through accessibility: it need not be in front.
Everything is its own: data, home folder, clipboard and port. The user's accounts,
settings and running Prospero are never seen."""
import json, os, pathlib, shutil, signal, socket, subprocess, sys, tempfile, time, urllib.error, urllib.request
here = pathlib.Path(__file__).resolve().parent; mac = here.parent
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
class App:
    def __init__(self, theme="dark", language="zh", files=None, prefs=None, env=None, size="1380 800"):
        self.language = language
        self.binary = os.environ.get("PROSPERO_RUST_BINARY", str(mac.parent.parent / "target/release/prosperod-rs"))
        # Leave room for /daemon/control.sock under long macOS temporary paths.
        self.work = pathlib.Path(os.path.realpath(tempfile.mkdtemp(prefix="p-"))); self.data = self.work / "daemon"; self.home = self.work / "home"
        self.board = "prospero-test-" + self.work.name; self.done = []
        self.shots = pathlib.Path(os.environ["SHOTS"]) if "SHOTS" in os.environ else None
        if self.shots: self.shots.mkdir(parents=True, exist_ok=True)
        for tool in ("key", "press", "board", "pointer", "type"):
            out = mac / f".build/{tool}"
            if not out.exists() or out.stat().st_mtime < (here / f"{tool}.swift").stat().st_mtime: subprocess.run(["swiftc", "-O", str(here / f"{tool}.swift"), "-o", str(out)], check=True)
        self.project = self.work / "website"
        for folder in (self.project, self.work / "desktop", self.home, self.work / "trash"): folder.mkdir(parents=True)
        for name, text in (files or {}).items(): (self.work / name).parent.mkdir(parents=True, exist_ok=True); (self.work / name).write_text(text)
        (self.work / "desktop/native.json").write_text(json.dumps({"theme": theme, "language": language, "projects": [str(self.project)], **(prefs or {})}))
        with socket.socket() as free: free.bind(("127.0.0.1", 0)); self.port = free.getsockname()[1]
        self.data.mkdir(); (self.data / "config.json").write_text(json.dumps({"port": self.port, "bind": "127.0.0.1"})); self.data.chmod(0o700); (self.data / "config.json").chmod(0o600)
        # The daemon probes accounts on launch and adds the login PATH. Never
        # discover the user's tools, even for agents a test doesn't exercise.
        self.env = {k: os.environ[k] for k in ("USER", "LANG", "TMPDIR", "DEVELOPER_DIR") if k in os.environ}
        self.env.update(HOME=str(self.home), CFFIXED_USER_HOME=str(self.home), SHELL="/bin/zsh", PATH="/usr/bin:/bin:/usr/sbin:/sbin",
            CLAUDE_CONFIG_DIR=str(self.home / ".claude"), CODEX_HOME=str(self.home / ".codex"), PROSPERO_RUST_HOME=str(self.work), PROSPERO_QUIET="1", PROSPERO_APP_DAEMON=self.binary,
            PROSPERO_PASTEBOARD=self.board, PROSPERO_TRASH=str(self.work / "trash"), PROSPERO_REMOTE_VAULT=str(self.home / "vault"))
        for agent in ("CLAUDE", "CODEX", "PI", "AGY", "OPENCODE", "DEEPSEEK"):
            self.env[f"PROSPERO_{agent}_BIN"] = str(self.home / "missing" / agent.lower())
        self.env.update(env or {})
        self.size = size; self.app = None; self.launch()
    def T(self, en, zh): return zh if self.language == "zh" else en
    def launch(self):
        self.app = subprocess.Popen([os.environ.get("PROSPERO_APP", str(mac / ".build/ProsperoDev.app")) + "/Contents/MacOS/Prospero", "-NSWindow Frame main", f"60 80 {self.size} 0 0 1470 923"], stdout=open(self.work / "app.log", "a"), stderr=subprocess.STDOUT, env=self.env)
    def call(self, path, body=None, method=None):
        c = json.loads((self.data / "connection.json").read_text())
        r = urllib.request.Request(c["baseUrl"] + path, None if body is None else json.dumps(body).encode(), {"authorization": "Bearer " + c["token"], "content-type": "application/json"}, method=method)
        with opener.open(r, timeout=30) as f: return json.loads(f.read() or b"null")
    def until(self, test, what, seconds=10):
        end = time.time() + seconds
        while time.time() < end:
            try:
                if test(): return
            except (OSError, ValueError, KeyError, IndexError, StopIteration): pass
            time.sleep(.05)
        self.shot("failed"); raise SystemExit(f"--- texts\n{self.texts()[-2500:]}\n--- buttons\n{self.buttons()[-2000:]}\n--- log\n{(self.work / 'app.log').read_text()[-800:]}\nFAIL {what}")
    def front(self):
        front = subprocess.run("lsappinfo info -only pid $(lsappinfo front)", shell=True, capture_output=True, text=True).stdout
        if f"={self.app.pid}" not in front.replace(" ", ""): raise SystemExit("INTERRUPTED: another program is in front; run this again on an idle Mac")
    def run(self, tool, *args):
        # Shortcuts reach only the front app.
        if tool == "key" and "c" in "".join(map(str, args[2:])): self.front()
        return subprocess.run([str(mac / f".build/{tool}"), *map(str, args)], capture_output=True, text=True)
    def command(self, title):
        """An item of the menu bar. Those have a window to act on only in the front app."""
        self.front(); self.press("%" + title)
    def press(self, title, seconds=10):
        last = [""]
        def go(): r = self.run("press", self.app.pid, title); last[0] = r.stderr.strip(); return r.returncode == 0
        try: self.until(go, f"press {title!r}", seconds)
        except SystemExit as e: raise SystemExit(f"{e} {last[0]}")
        time.sleep(.15)
    def fill(self, label, text, enter=True):
        self.press(f"~{label}"); self.press(f":{label}={text}")
        if enter: self.run("key", self.app.pid, 36, ""); time.sleep(.15)
    def type(self, text):
        """Into the terminal on screen, with Return."""
        self.press("~Terminal"); self.run("type", self.app.pid, text); time.sleep(.1)
    def choose(self, menu, item):
        # A menu asked for while its row is being replaced does not open.
        def go(): self.run("press", self.app.pid, menu); time.sleep(.4); return any(self.run("press", self.app.pid, item).returncode == 0 or time.sleep(.2) for _ in range(5))
        self.until(go, f"choose {item!r} from {menu!r}", 15); time.sleep(.15)
    def texts(self): return self.run("press", self.app.pid, "=").stdout
    def buttons(self): return self.run("press", self.app.pid, "-").stdout
    def sees(self, *words, seconds=10):
        for word in words: self.until(lambda: word in self.texts(), f"the text {word!r}", seconds)
    def offers(self, *names, seconds=10):
        for name in names: self.until(lambda: name in self.buttons().split("\n"), f"a control {name!r}", seconds)
    def gone(self, word, seconds=10): self.until(lambda: word not in self.texts(), f"no text {word!r}", seconds)
    def shot(self, name):
        if self.shots:
            time.sleep(.5); w = [l.split() for l in self.run("pointer", self.app.pid, "windows").stdout.split("\n") if l]
            if w: subprocess.run(["screencapture", "-x", "-o", "-l", w[0][0], str(self.shots / f"{name}.png")])
    def prefs(self): return json.loads((self.work / "desktop/native.json").read_text())
    def clipboard(self): return self.run("board", self.board, "-").stdout
    def ok(self, name): self.done.append(name); print("ok  ", name, flush=True)
    def __enter__(self):
        try: self.until(lambda: self.call("/v1/health")["status"], "the daemon", 20); time.sleep(.5); return self
        except BaseException:
            self.__exit__(*sys.exc_info())
            raise
    def __exit__(self, kind, error, trace):
        try: hosts = [int(p) for p in subprocess.run(["pgrep", "-f", str(self.work)], capture_output=True, text=True).stdout.split()]
        except ValueError: hosts = []
        self.app.terminate()
        try: self.app.wait(10)
        except subprocess.TimeoutExpired: self.app.kill()
        time.sleep(.3)
        # Only processes that name this test's own folder.
        for pid in hosts:
            if pid != os.getpid():
                try: os.kill(pid, signal.SIGTERM)
                except ProcessLookupError: pass
        if kind is None: shutil.rmtree(self.work, ignore_errors=True)
        else: print("kept", self.work)
