# Local WireGuard hub comparison

This Go module is a standalone benchmark fixture. It uses three wireguard-go
devices in one process. The phone and Mac ends each have their own gVisor
network stack. The hub feeds authenticated inner IP packets back to WireGuard,
which routes them to the opposite peer using its allowed IPs. The three
private keys are generated in memory for each run. All physical sockets bind
to 127.0.0.1 or ::1. No OS tunnel, route, DNS, firewall or privilege changes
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
A missing echo gives a null time. The standalone run changes only the
source port. The bridge also supports a change of IP address. Neither uses a
cellular radio or actual Wi-Fi handover.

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

The bridge prints its loopback port on startup. See the commands below.
Traffic counts cover attempted outer UDP payloads,
including packets dropped by the shaper. `phoneBytes` and `macBytes` include
both directions of their respective legs and sum to `bytes`. Add 28 bytes
per packet for UDP and IPv4 headers or 48 for UDP and IPv6. The driver's
inner WebSocket byte counter excludes those headers and tunnel traffic. Compare the measured
loss models separately. The WebSocket proxy simulates a TCP delivery stall
per read, while this shaper drops individual UDP datagrams.

## Shared UDP shaper

For QUIC, use the same executable with `-quic <sidecar-port> -front
<daemon-port> -phone <client-port>` and identical delay, jitter, loss, seed
and bandwidth flags. All three UDP ports must be distinct. Start the sidecar
on 127.0.0.1. For address changes, build it with `--features bench-loopback`
and start it with `PROSPERO_BENCH_DUAL_LOOPBACK=1` to receive on ::1 too.
After `{"ready":true}`, point each peer at its own IPv4 loopback front port.
Each mapping forwards opaque datagrams to the sidecar. A new mapping is
allocated per peer socket, with a limit of 255 per leg per trial.

Both bridge modes accept one command per line on stdin and return one JSON
object per line. Use `stats` to read cumulative packet, byte and loss counts.
`roam` changes the phone's outer source port. `address` changes both port and
address between IPv4 and IPv6 loopback. Both directions retain their
existing queues. Outbound packets already in flight can reach the server,
but the shaper drops all replies to the retired mapping, including queued
replies and path validation packets.
WireGuard keeps its peers and keys, and learns the new phone endpoint from
authenticated packets. For QUIC the change happens at the local NAT, keeping
the application's UDP socket unchanged. `block` drops new phone datagrams
in both directions and `unblock` restores delivery. Control replies are
`{"ok":true}`, except for WireGuard's existing `{"roamed":true}` on `roam`.

The WireGuard bridge also accepts `restart`. It closes the hub device,
creates a fresh device with the same in-memory identity and UDP port, and
restores the static peer configuration. The phone and Mac keep their
existing devices and TCP sockets. The reply confirms the hub is listening
again. Recovery still depends on WireGuard handshakes and any pending TCP
retransmissions, which may take many seconds. Time a successful exchange
over the original connection separately.

The shaper applies one queue per direction per leg. This matches the link
model across protocols. Packet sizes, timings and retransmissions differ,
so a common seed does not imply identical loss events.
