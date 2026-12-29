# Local WireGuard hub comparison

This Go module is a standalone benchmark fixture. It uses three wireguard-go
devices in one process. The phone and Mac ends each have their own gVisor
network stack. The hub feeds authenticated inner IP packets back to WireGuard,
which routes them to the opposite peer using its allowed IPs. The three
private keys are generated in memory for each run. The OS sees only IPv4
loopback sockets. No OS tunnel, route, DNS, firewall or privilege changes
are required.

## Build and run

From this directory, set `scratch` to an absolute path for disposable build
products. Use Go 1.23.1 or later. The first build needs module downloads.

```sh
mkdir -p "$scratch"/tmp
export GOPATH="$scratch/go" GOCACHE="$scratch/cache" TMPDIR="$scratch/tmp"
export GOMODCACHE="$scratch/mod" GOWORK=off
go build -mod=readonly -o "$scratch/wgbench" .
"$scratch/wgbench" -samples 1000
"$scratch/wgbench" -samples 100 -delay 10
"$scratch/wgbench" -samples 100 -delay 10 -jitter 4 -mbps 20 -loss .02 -seed 42
```

Each standalone invocation measures a raw UDP echo from phone to hub to Mac
and back, then the same 64-byte echo inside the WireGuard hub. `coldMs` is a
separate first exchange, including two peer handshakes on the tunnel path.
The percentiles are milliseconds for received echoes only. Check `received`
against `samples` for missing packets. `roamMs` includes changing the phone's
outer UDP source port and completing one more echo using existing keys.
A missing echo gives a null time. This simulates a change in network address.
It does not exercise a cellular radio or actual Wi-Fi handover.

Delay and uniform jitter are milliseconds on each of four directed legs.
A 10 ms delay per leg gives a nominal 40 ms round trip. The local scheduler,
UDP, copying and the harness add time. The shaper serializes each direction
independently and drops actual outer datagrams with the specified probability.
No user-space retransmission is added to the UDP echo. A TCP flow inside
WireGuard still experiences congestion control and retransmission.

## Prospero over the tunnel

Pass `--mode direct --wireguard "$scratch/wgbench" --actions roam drop` to
the sibling `round3/run.py` along with the usual fixture paths. The driver
starts the bridge with `-target` set to the disposable daemon's TCP port.
The phone talks to a local TCP forwarder, which dials the Mac's inner TCP
listener via WireGuard. That listener connects to the daemon on loopback.
The bridge copies bytes without parsing Prospero messages. Prospero keeps
its own encrypted session inside the tunnel. The bridge adds loopback TCP
and copying overhead compared with a kernel tunnel. A drop forces a fresh
inner connection while the WireGuard peers remain up. A roam keeps the
inner connection alive.

The bridge prints its loopback port on startup and accepts `stats` and
`roam` lines on stdin. Traffic counts cover attempted outer UDP payloads,
including packets dropped by the shaper. `phoneBytes` and `macBytes` include
both directions of their respective legs and sum to `bytes`. Add 28 bytes
per packet for UDP and IPv4 headers. The driver's inner WebSocket byte
counter excludes those headers and tunnel traffic. Compare the measured
loss models separately. The WebSocket proxy simulates a TCP delivery stall
per read, while this shaper drops individual UDP datagrams.
