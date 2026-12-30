"""Loopback only. See README.md. No packet capture, persisted credentials or network changes."""
import argparse
import asyncio
import base64
import collections
import json
import math
import pathlib
import random
import secrets
import shutil
import signal
import socket
import tempfile

Path = pathlib.Path
LOCAL = "127.0.0.1"
PIPE = asyncio.subprocess.PIPE


def port():
    with socket.socket() as sock:
        sock.bind((LOCAL, 0))
        return sock.getsockname()[1]


class Proxy:
    """Delay each direction independently. Keep TCP ordering, including through synthetic loss."""
    def __init__(self, args, target):
        self.target = target
        self.args = args
        self.rng = random.Random(args.seed)
        self.enabled = True
        self.peers = {}
        self.count = collections.Counter()
        self.phase = "setup"
        self.stalls = 0
        self.paused = asyncio.Event()
        self.paused.set()
        self.downlink = asyncio.Event()
        self.downlink.set()
        self.trace = []
        self.start_time = asyncio.get_running_loop().time()

    def record(self, path, kind, size=0):
        if self.phase not in ("begin", "restart", "drop", "wake", "directUp", "directDown", "keyStart", "roam"):
            return
        ms = (asyncio.get_running_loop().time() - self.start_time) * 1000
        self.trace.append([self.phase, round(ms, 2), path, kind, size])

    async def start(self):
        self.server = await asyncio.start_server(self.accept, LOCAL, 0)
        return self.server.sockets[0].getsockname()[1]

    def drop(self, *kinds):
        for peer, kind in list(self.peers.items()):
            if not kinds or kind in kinds:
                peer.transport.abort()

    async def accept(self, front, client):
        if not self.enabled:
            client.close()
            return
        try:
            request = await front.readuntil(b"\r\n\r\n")
            path = request.split(b" ", 2)[1].split(b"?")[0].decode().split("/")[-1]
            if path not in ("host", "stream", "client", "ws"):
                return
            self.record(path, "attempt")
            back, upstream = await asyncio.open_connection(LOCAL, self.target)
            self.peers[client] = path
            tasks = [asyncio.create_task(self.forward(path, front, upstream, "up", request)),
                     asyncio.create_task(self.forward(path, back, client, "down"))]
            try:
                await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            finally:
                for task in tasks:
                    task.cancel()
                await asyncio.gather(*tasks, return_exceptions=True)
                upstream.close()
        except (OSError, asyncio.IncompleteReadError):
            pass
        finally:
            self.record(self.peers.pop(client, "unknown"), "close")
            client.close()

    async def forward(self, path, source, sink, direction, initial=None):
        queue = asyncio.Queue(64)
        loop = asyncio.get_running_loop()
        delay = self.args.delay * (2 if path == "ws" else 1)

        async def receive():
            data = initial
            available = last = 0
            while True:
                if data is None:
                    try:
                        data = await source.read(16384)
                    except ConnectionError:
                        data = b""
                if not data:
                    await queue.put((last, data))
                    return
                self.record(path, direction, len(data))
                self.count[path + "_" + direction] += len(data)
                available = max(available, loop.time())
                if self.args.mbps:
                    available += len(data) * 8 / (self.args.mbps * 1e6)
                lag = max(0, delay + self.rng.uniform(-self.args.jitter, self.args.jitter))
                # A lost segment holds up delivery of subsequent TCP bytes until retransmission.
                if self.rng.random() < self.args.loss:
                    self.stalls += 1
                    lag += 80
                last = max(last, available + lag / 1000)
                await queue.put((last, data))
                data = None

        task = asyncio.create_task(receive())
        try:
            while True:
                due, data = await queue.get()
                if not data:
                    return
                if path in ("client", "ws"):
                    await self.paused.wait()
                    if direction == "down":
                        await self.downlink.wait()
                if due > loop.time():
                    await asyncio.sleep(due - loop.time())
                sink.write(data)
                await sink.drain()
        finally:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)


async def stop(child):
    if child is not None and child.returncode is None:
        child.terminate()
        try:
            await asyncio.wait_for(child.wait(), 3)
        except asyncio.TimeoutError:
            child.kill()
            await child.wait()


def summary(values):
    values = sorted(values)
    return dict(n=len(values), **{f"p{q}": round(values[math.ceil(q * len(values) / 100) - 1], 3)
                                 for q in (50, 95, 99)})


async def tcp_floor(args):
    """Measure the four timer wakeups independently of application and forwarding work."""
    async def echo(source, sink):
        try:
            while data := await source.read(16384):
                sink.write(data)
                await sink.drain()
        finally:
            sink.close()

    async with await asyncio.start_server(echo, LOCAL, 0) as server:
        mac = Proxy(args, server.sockets[0].getsockname()[1])
        phone = Proxy(args, await mac.start())
        async with mac.server:
            port = await phone.start()
            async with phone.server:
                reader, writer = await asyncio.open_connection(LOCAL, port)
                samples = []
                try:
                    # Let both taps identify the leg before starting the clock.
                    for i in range(args.floor_samples + 1):
                        block = b"GET /client HTTP/1.1\r\n\r\n" if not i else bytes(100)
                        start = asyncio.get_running_loop().time()
                        writer.write(block)
                        await writer.drain()
                        if await asyncio.wait_for(reader.readexactly(len(block)), 5) != block:
                            raise RuntimeError("raw TCP echo changed")
                        if i:
                            samples.append((asyncio.get_running_loop().time() - start) * 1000)
                finally:
                    writer.close()
                    await writer.wait_closed()
                return summary(samples)


async def run(args, home):
    home = home.resolve()
    data = home / "daemon"
    env = dict(HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(home) + "/",
               PROSPERO_RUST_HOME=str(home), PATH="/usr/bin:/bin:/usr/sbin:/sbin",
               SHELL="/bin/sh", LANG="en_US.UTF-8")
    async def child(*command, cwd=home):
        return await asyncio.create_subprocess_exec(*command, cwd=cwd, env=env, stdin=PIPE, stdout=PIPE)
    async def capture(*command):
        proc = await child(*command)
        out, _ = await proc.communicate()
        if proc.returncode:
            raise RuntimeError("fixture setup failed")
        return out.decode().strip()
    async def start_relay(listen=0):
        proc = await child(shutil.which("node"), "--import", "tsx", args.relay, str(listen),
                           cwd=args.relay.parent.parent)
        try:
            return proc, json.loads(await asyncio.wait_for(proc.stdout.readline(), 15))["port"]
        except BaseException:
            await stop(proc)
            raise
    async def read_cpu():
        relay.send_signal(signal.SIGUSR2)
        return json.loads(await asyncio.wait_for(relay.stdout.readline(), 5))

    async def control(proc, command):
        proc.stdin.write((command + "\n").encode())
        return json.loads(await asyncio.wait_for(proc.stdout.readline(), 5))

    async def start_sidecar(bind):
        proc = await child(args.quic, f"{LOCAL}:{bind}", home / "q", home / "cert.der", home / "key.der")
        try:
            line = (await asyncio.wait_for(proc.stdout.readline(), 5)).decode().strip()
            if not line.startswith("listening 127.0.0.1:"):
                raise RuntimeError("sidecar did not bind loopback")
            return proc, int(line.split(":")[-1])
        except BaseException:
            await stop(proc)
            raise

    (home / "fixture").write_text("""#!/usr/bin/python3
import os, tty, signal, select, sys
signal.alarm(240)
tty.setraw(0)
os.write(1, b'STARTED')
while True:
    if not select.select([0], [], [], .02)[0]:
        if len(sys.argv) == 1 and os.path.exists("resume"):
            with open("resume","rb") as f:
                data = f.read()
            os.remove("resume")
            os.write(1, data)
        continue
    key = os.read(0, 1)
    if not key: break
    if b'A' <= key <= b'P':
        with open("typed", "ab") as f:
            f.write(key)
    data = memoryview(b'x' * 524288 + b'BULK-END' if key == b'!' else key)
    while data:
        data = data[os.write(1, data):]
""")
    (home / "fixture").chmod(0o700)
    floor = await tcp_floor(args) if args.floor_samples else None
    chat = await capture(args.seed_chat, data)
    daemon = phone = relay = hub = sidecar = shaper = phone_proxy = None
    daemon_port = port()
    direct = Proxy(args, daemon_port)
    direct.enabled = args.mode == "direct"
    direct_port = await direct.start()
    proxy = Proxy(args, 0)
    relay_port = await proxy.start()
    try:
        if args.quic or args.probe_udp:
            # Pin a disposable localhost leaf only for the benchmark binaries.
            await capture(args.openssl, "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                          "-nodes", "-days", "1", "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1",
                          "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "extendedKeyUsage=serverAuth",
                          "-keyout", "key.pem", "-outform", "DER", "-out", "cert.der")
            await capture(args.openssl, "pkcs8", "-topk8", "-nocrypt", "-in", "key.pem", "-outform", "DER", "-out", "key.der")
            env["PROSPERO_BENCH_QUIC_CERT"] = str(home / "cert.der")
        if args.quic:
            env["RELAY_QUIC_SOCKET"] = str(home / "q")
            if "address" in args.actions:
                env["PROSPERO_BENCH_DUAL_LOOPBACK"] = "1"
            sidecar, udp = await start_sidecar(0 if args.shaper else relay_port)
            if args.shaper:
                # Dedicated front ports distinguish the two legs even after a
                # reconnect. Both TCP fronts forward to the same Node relay.
                phone_proxy = Proxy(args, 0)
                phone_port = await phone_proxy.start()
                shaper = await child(args.shaper, "-quic", str(udp), "-front", str(relay_port),
                                     "-phone", str(phone_port), "-delay", str(args.delay),
                                     "-jitter", str(args.jitter), "-mbps", str(args.mbps),
                                     "-loss", str(args.loss), "-seed", str(args.seed))
                if not json.loads(await asyncio.wait_for(shaper.stdout.readline(), 5))["ready"]:
                    raise RuntimeError("UDP shaper did not start")
                if args.udp_blocked and not (await control(shaper, "block"))["ok"]:
                    raise RuntimeError("UDP block failed")
            if args.wait_quic:
                env["PROSPERO_BENCH_WAIT_QUIC"] = "1"
        if args.wireguard:
            # The WireGuard harness shapes both legs at the UDP layer.
            # Leave our tap in place to measure the inner WebSocket.
            hub = await child(args.wireguard, "-target", str(daemon_port), "-delay", str(args.delay),
                              "-jitter", str(args.jitter), "-mbps", str(args.mbps),
                              "-loss", str(args.loss), "-seed", str(args.seed))
            direct.target = json.loads(await asyncio.wait_for(hub.stdout.readline(), 15))["port"]
            direct.args = argparse.Namespace(**{**vars(args), "delay": 0, "jitter": 0, "mbps": 0, "loss": 0})
        relay, proxy.target = await start_relay()
        config = dict(bind=LOCAL, port=daemon_port, relay=dict(enabled=True,
                      url=f"ws://{LOCAL}:{relay_port}", hostSecret=secrets.token_urlsafe(32)))
        (data / "config.json").write_text(json.dumps(config))
        pairing = await capture(args.daemon, "pair", "--dev", "--no-orchestration", "--data-dir", data)
        code = next(line for line in pairing.splitlines() if line.startswith("prospero://pair?d="))
        taps = [proxy, direct]
        if phone_proxy:
            phone_proxy.target = proxy.target
            taps.append(phone_proxy)
            prefix, payload = code.split("?d=", 1)
            fixture = json.loads(base64.urlsafe_b64decode(payload + "==="))
            fixture["relay"]["url"] = f"ws://{LOCAL}:{phone_port}"
            code = prefix + "?d=" + base64.urlsafe_b64encode(json.dumps(fixture).encode()).decode().rstrip("=")
        daemon = await child(args.daemon, "start", "--dev", "--home", data, "--no-bonjour")
        for _ in range(240):
            try:
                status = json.loads((data / "status.json").read_text())
                if status.get("relay", {}).get("state") == "online":
                    break
            except (OSError, ValueError):
                pass
            await asyncio.sleep(.05)
        else:
            raise RuntimeError("daemon did not sync")
        if args.mode != "direct":
            before = await read_cpu()
        if args.chat_echo:
            env["PROSPERO_BENCH_CHAT_ECHO"] = "1"
        phone = await child(args.phone, args.mode, str(args.samples), str(direct_port), chat, *args.actions)
        phone.stdin.write((code + "\n").encode())
        stats = {"mode": args.mode, "delay": args.delay, "jitter": args.jitter,
                 "loss": args.loss, "seed": args.seed, "mbps": args.mbps}
        if floor:
            stats["tcpFloor"] = floor
        index = 0
        previous = collections.Counter()
        wg_counts = {}
        wire = {}
        while True:
            line = await asyncio.wait_for(phone.stdout.readline(), max(60, args.samples * 2))
            if not line:
                raise RuntimeError("phone exited before completion")
            event = json.loads(line)
            phase = event.pop("mark")
            for item in taps:
                item.phase = phase
                item.start_time = asyncio.get_running_loop().time()
            counts = sum((item.count for item in taps), collections.Counter())
            wire[phase] = dict(counts - previous)
            previous = counts
            if (hub or shaper) and phase in ("connected", "keyStart", "keyEnd", "bulk", "done"):
                wg_counts[phase] = await control(hub or shaper, "stats")
            stats.update(event)
            if phase == "connected" and args.wait_quic and not stats.get("quic"):
                raise RuntimeError("workload did not use QUIC")
            if phase == "connected" and args.udp_blocked and stats.get("quic"):
                raise RuntimeError("failed to block UDP")
            if (phase in ("connected", "bulk") and stats.get("quic")) or phase in ("roamBack", "addressBack", "loseWSBack") and shaper:
                check = await read_cpu()
                if check["active"] != 1 or check["admissions"] != 1:
                    raise RuntimeError("expected one continuous QUIC relay stream")
            if event.get("exact") is False:
                raise RuntimeError("bulk data changed")
            if phase == "chat" and args.chat_echo and not event.get("chatEcho"):
                raise RuntimeError("no concurrent chat echo")
            if args.verbose:
                print(phase, {k: v for k, v in event.items() if not isinstance(v, list)}, flush=True)
            if phase == "keyEnd":
                stats["keyBytes"] = sum(v for k, v in wire[phase].items()
                                        if k.startswith(("client_", "ws_"))) / args.samples
            if phase == "bulk" and args.mode != "direct":
                after = await read_cpu()
                stats["relayCpuMs"] = (after["user"] + after["system"] - before["user"] - before["system"]) / 1000
                stats["relayRSS"] = after["rss"]
            def marker():
                (home / "tmp-marker").write_bytes(f"RESUME-{index}".encode())
                (home / "tmp-marker").rename(home / "resume")
            if phase == "drop":
                if event.get("dropWasQUIC"):
                    relay.send_signal(signal.SIGHUP)
                    if json.loads(await asyncio.wait_for(relay.stdout.readline(), 5))["cut"] != 1:
                        raise RuntimeError("no admitted QUIC data leg to cut")
                else:
                    (phone_proxy or proxy).drop("client")
                    direct.drop()
            if phase == "hubRestart":
                reboot = asyncio.get_running_loop().time()
                if not (await control(hub, "restart"))["ok"]:
                    raise RuntimeError("WireGuard hub failed to restart")
                stats["rebootMs"] = (asyncio.get_running_loop().time() - reboot) * 1000
            if phase == "outage":
                if not (await control(hub or shaper, "block"))["ok"]:
                    raise RuntimeError("UDP block failed")
                async def restore():
                    await asyncio.sleep(1)
                    await control(hub or shaper, "unblock")
                unblock = asyncio.create_task(restore())
            if phase == "outageBack":
                await unblock
            if phase == "loseWS":
                if not event["loseWSWasQUIC"] or "client" not in phone_proxy.peers.values():
                    raise RuntimeError("expected a QUIC link with a live standby")
                phone_proxy.drop("client")
            if phase == "loseWSBack" and "client" not in phone_proxy.peers.values():
                raise RuntimeError("standby was not replaced")
            if phase in ("roam", "address", "upgrade", "autoUpgrade", "blackhole"):
                command = {"upgrade": "unblock", "autoUpgrade": "unblock", "blackhole": "block"}.get(phase, phase)
                answer = await control(hub or shaper, command)
                if not (answer.get("roamed") or answer.get("ok")):
                    raise RuntimeError("endpoint rebind failed")
            if phase == "restart":
                reboot = asyncio.get_running_loop().time()
                relay.kill()
                await relay.wait()
                marker()
                if sidecar:
                    await stop(sidecar)
                    sidecar, udp = await start_sidecar(udp)
                relay, proxy.target = await start_relay(proxy.target)
                stats["rebootMs"] = (asyncio.get_running_loop().time() - reboot) * 1000
            if phase == "wake":
                proxy.paused.clear()
                asyncio.get_running_loop().call_later(5, proxy.paused.set)
            if phase == "directUp":
                direct.enabled = True
            if phase == "directDown":
                direct.enabled = False
                direct.drop()
            if phase in ("drop", "wake", "directDown", "blackhole"):
                marker()
            if phase in args.actions and phase != "stall":
                index += 1
            if phase == "stall":
                proxy.downlink.clear()
                direct.downlink.clear()
            phone.stdin.write(b"next\n")
            if phase == "stall":
                loop = asyncio.get_running_loop()
                start = loop.time()
                typed = home / "typed"
                while not typed.exists() or typed.read_bytes() != b"ABCDEFGHIJKLMNOP":
                    if loop.time() - start > 3:
                        raise RuntimeError("input blocked behind bulk output")
                    await asyncio.sleep(.001)
                stats["stallInputMs"] = (loop.time() - start) * 1000
                proxy.downlink.set()
                direct.downlink.set()
            if phase == "done":
                break
        if await phone.wait():
            raise RuntimeError("failed client")
        stats["stalls"] = sum(item.stalls for item in taps)
        stats["wire"] = wire
        if hub:
            stats["wireguard"] = wg_counts
        if shaper:
            stats["udp"] = wg_counts
        stats["trace"] = sum((item.trace for item in taps), [])
        stats["echo"] = summary(stats["keys"])
        stats["underLoad"] = summary(stats["loaded"])
        if args.out:
            with args.out.open("a") as output:
                print(json.dumps(stats), file=output)
        print(json.dumps({k: v for k, v in stats.items() if k not in ("wire", "keys", "loaded", "chatEcho", "trace")}), flush=True)
    finally:
        await stop(phone)
        await stop(hub)
        await stop(shaper)
        await stop(sidecar)
        await stop(daemon)
        for item in (proxy, direct, phone_proxy):
            if item is None:
                continue
            item.server.close()
            item.drop()
        await stop(relay)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("daemon", "phone", "seed-chat", "scratch"):
        parser.add_argument("--" + name, type=Path, required=True)
    parser.add_argument("--relay", type=Path, default=Path(__file__).resolve().parents[1] / "local.ts")
    parser.add_argument("--mode", choices=["relay", "auto", "direct"], default="auto")
    parser.add_argument("--wireguard", type=Path, help="local wgbench executable for --mode direct")
    parser.add_argument("--quic", type=Path, help="local prospero-relay-quic executable")
    parser.add_argument("--openssl", default=shutil.which("openssl"), help="OpenSSL 3 for disposable test leaves")
    parser.add_argument("--shaper", type=Path, help="wgbench executable in UDP proxy mode")
    parser.add_argument("--probe-udp", action="store_true", help="enable QUIC attempts against a WS-only fixture")
    parser.add_argument("--wait-quic", action="store_true", help="require the negotiated QUIC path before testing")
    parser.add_argument("--udp-blocked", action="store_true")
    parser.add_argument("--chat-echo", action="store_true", help="also type while decoding the first chat page")
    parser.add_argument("--delay", type=float, default=0, help="one way ms on EACH relay leg")
    parser.add_argument("--jitter", type=float, default=0, help="uniform +/- ms")
    parser.add_argument("--mbps", type=float, default=0)
    parser.add_argument("--loss", type=float, default=0, help="probability of an 80ms TCP stall per read")
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--samples", type=int, default=100)
    parser.add_argument("--floor-samples", type=int, default=0, help="calibrate the four TCP proxy delays")
    parser.add_argument("--repeat", type=int, default=1)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--actions", nargs="*", default=["drop"],
                        choices=["drop", "restart", "wake", "directUp", "directDown", "stall", "roam", "address",
                                 "upgrade", "autoUpgrade", "loseWS", "blackhole", "outage", "hubRestart"])
    args = parser.parse_args()
    if args.samples < 1 or args.repeat < 1 or min(args.mbps, args.delay, args.jitter, args.floor_samples) < 0 or not 0 <= args.loss <= 1:
        parser.error("use positive counts, non-negative delays and a loss rate in [0,1]")
    if len(args.actions) != len(set(args.actions)):
        parser.error("use each action once")
    if args.wireguard:
        if args.mode != "direct":
            parser.error("--wireguard requires --mode direct")
        args.wireguard = args.wireguard.resolve(strict=True)
    if (args.wait_quic or args.shaper) and (not args.quic or args.mode == "direct"):
        parser.error("--wait-quic and --shaper require --quic in relay or auto mode")
    if args.quic and not args.shaper and (args.loss or args.delay or args.jitter or args.mbps):
        parser.error("use --shaper to apply network shaping to QUIC")
    if args.quic and any(a in args.actions for a in ("stall", "wake")):
        parser.error("stall and wake are TCP fixtures, use blackhole for UDP")
    if args.udp_blocked and (not args.shaper or args.wait_quic):
        parser.error("--udp-blocked requires --shaper and no --wait-quic")
    if ("upgrade" in args.actions or "autoUpgrade" in args.actions) and not args.udp_blocked:
        parser.error("upgrade and autoUpgrade require --udp-blocked")
    if "loseWS" in args.actions and not (args.shaper and args.wait_quic):
        parser.error("loseWS requires --shaper and --wait-quic")
    if "blackhole" in args.actions and not args.shaper:
        parser.error("blackhole requires --shaper")
    if "hubRestart" in args.actions and not args.wireguard:
        parser.error("hubRestart requires --wireguard")
    if any(a in args.actions for a in ("roam", "address", "outage")) and not (args.wireguard or args.shaper):
        parser.error("migration and outage require --wireguard or --shaper")
    if args.mode == "direct" and any(a not in ("drop", "stall", "roam", "address", "outage", "hubRestart") for a in args.actions):
        parser.error("invalid direct action")
    if "directUp" in args.actions or "directDown" in args.actions:
        if args.mode != "auto" or args.actions[-2:] != ["directUp", "directDown"]:
            parser.error("end an auto run with directUp directDown")
    for field in ("phone", "daemon", "seed_chat", "relay"):
        setattr(args, field, getattr(args, field).resolve(strict=True))
    for field in ("quic", "shaper"):
        if getattr(args, field):
            setattr(args, field, getattr(args, field).resolve(strict=True))
    for _ in range(args.repeat):
        with tempfile.TemporaryDirectory(dir=args.scratch) as folder:
            asyncio.run(run(args, Path(folder)))
