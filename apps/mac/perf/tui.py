#!/usr/bin/env python3
"""A raw terminal program, on a local pty (--pty) or in the real app (dark zh).
The latter needs an unlocked Mac with Accessibility and a US keyboard layout."""
import os, pathlib, re, select, subprocess, sys, tempfile, time

program = r'''
import os, pathlib, select, sys, termios, tty
def show(words): os.write(1, words.encode())
old = termios.tcgetattr(0)
tty.setraw(0)
try:
    show("original screen\r\n")
    show("\033[?1049h\033[2J\033[H\033]2;Fixture Title\007\033[?2004h\033[6 q")
    show("\033[38;2;10;220;180m中文🙂\033[0m\r\n\033]8;;https://example.invalid/\033\\link\033]8;;\033\\\r\n")
    show("fixture ready")
    with open("input", "wb", buffering=0) as log:
        for mode, sequence in [
            ("application", "\033[?1h"), ("kitty", "\033[>1u"), ("mouse", "\033[<u\033[?1000h\033[?1006h"), ("finish", "")
        ]:
            while not pathlib.Path(mode).exists():
                if select.select([0], [], [], .02)[0]:
                    data = os.read(0, 8192)
                    if not data: sys.exit()
                    log.write(data)
            show(sequence + "\r\n" + mode + " mode")
    show("\033[?1000l\033[?1006l\033[?1l\033[?2004l\033[?1049lback on main")
    os.read(0, 1)
finally:
    termios.tcsetattr(0, termios.TCSANOW, old)
'''

# Ghostty's legacy and Kitty disambiguation encodings. Option-arrows and
# Shift-Return are Prospero's explicit shell/TUI bindings.
keys = [(126, "", b"\x1b[A"), (116, "", b"\x1b[5~"), (96, "", b"\x1b[15~"),
        (8, "t", b"\x03"), (11, "o", b"\x1bb"), (123, "o", b"\x1bb"), (36, "s", b"\x1b[13;2u")]
application = [(126, "", b"\x1bOA"), (115, "", b"\x1bOH"), (119, "", b"\x1bOF")]
kitty = [(53, "", b"\x1b[27u"), (122, "", b"\x1b[P"), (51, "t", b"\x1b[127;5u")]
text = "中文🙂"
paste = b"\x1b[200~" + text.encode() + b"\x1b[201~"

def reference():
    """Check the fixture's mode changes and raw-byte log independently of the app."""
    with tempfile.TemporaryDirectory() as folder:
        project = pathlib.Path(folder)
        master, slave = os.openpty()
        proc = subprocess.Popen([sys.executable, "-B", "-c", program], cwd=project, stdin=slave, stdout=slave, stderr=slave)
        def see(word):
            data = b""
            while word not in data:
                assert select.select([master], [], [], 3)[0], data
                data += os.read(master, 8192)
            return data
        expected = b""
        try:
            first = see(b"fixture ready")
            assert b"\x1b[?1049h" in first and text.encode() in first and b"\x1b[?2004h" in first
            for group, mode in [(keys, "application"), (application, "kitty"), (kitty, "mouse"), ([], "finish")]:
                data = b"".join(key[2] for key in group) if group else paste
                os.write(master, data); expected += data
                log = project / "input"
                for _ in range(300):
                    if log.exists() and log.read_bytes() == expected: break
                    time.sleep(.01)
                assert log.read_bytes() == expected
                (project / mode).touch()
                if group: see(mode.encode() + b" mode")
                else: assert b"\x1b[?1049l" in see(b"back on main")
            os.write(master, b"x")
            assert proc.wait(5) == 0
            print("pty fixture OK", len(expected), "bytes")
        finally:
            if proc.poll() is None: proc.terminate(); proc.wait()
            os.close(master); os.close(slave)

def app():
    from ui import App
    with App(*sys.argv[1:], files={"website/probe.py": program}) as a:
        a.call("/v1/terminals", {"title": "Fixture", "agent": "custom", "workspace": str(a.project),
            "command": "exec /usr/bin/python3 -B probe.py", "size": {"cols": 80, "rows": 24}})
        a.sees("fixture ready", text, "link", seconds=20); a.gone("original screen")
        a.press("~Terminal"); a.shot("alternate")
        log = a.project / "input"
        def check(data, action):
            before = log.read_bytes()
            action()
            a.until(lambda: len(log.read_bytes()) >= len(before) + len(data), f"input {data}")
            assert log.read_bytes() == before + data, (log.read_bytes()[len(before):], data)
        for group, mode in [(keys, "application"), (application, "kitty"), (kitty, "mouse")]:
            for code, flags, data in group: check(data, lambda: a.run("key", a.app.pid, code, flags))
            if group == keys:
                a.run("board", a.board, text)
                check(paste, lambda: a.run("key", a.app.pid, 9, "c"))
                check(text.encode() + b"\r", lambda: a.run("type", a.app.pid, text))
            (a.project / mode).touch()
            a.sees(mode + " mode")
            a.ok("entered " + mode)
        a.run("pointer", a.app.pid, "click", 600, 300)
        a.until(lambda: re.search(rb"\x1b\[<0;\d+;\d+M\x1b\[<0;\d+;\d+m", log.read_bytes()), "SGR mouse down/up")
        (a.project / "finish").touch()
        a.sees("original screen", "back on main"); a.gone("fixture ready")
        a.run("key", a.app.pid, 0, "c"); a.run("key", a.app.pid, 8, "c")
        a.until(lambda: "original screen" in a.clipboard(), "copy from restored primary screen")
        a.shot("main"); a.ok("mouse, alternate screen, selection and copy")
        a.run("key", a.app.pid, 36, "")

if __name__ == "__main__":
    if sys.argv[1:] == ["--pty"]: reference()
    else: app()
