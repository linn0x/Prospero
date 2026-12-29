# Phone → relay → daemon on loopback

This runs the shared Swift phone client, the real Node forwarding and control
code with in-memory stores, and a Rust daemon in a fresh temporary directory.
The benchmark creates its own test pairing over stdin and runs a raw echo PTY
and a second PTY for bulk output. It does not need an app install, messages
from a personal account, a kernel interface, or a running relay. QUIC uses
TLS with a disposable localhost certificate. The WebSocket fixture runs
without outer TLS. Neither includes a production reverse proxy, persistent
relay storage, radio, SwiftTerm draw or UIKit layout. Use a disposable build directory on an Apple silicon Mac with
Xcode, Swift 6, Python 3.11+, Node 22.13+ and the repo's Rust toolchain.

## Build

Run from the repository root. Use a fresh absolute path in `S`. The copy
below keeps npm install and TypeScript products in scratch. Use a shell with
no proxy variables and an isolated home and caches for reproducibility.

```sh
export S="$(mktemp -d)"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export CARGO_TARGET_DIR="$S/target" TMPDIR="$S/tmp/"
export CLANG_MODULE_CACHE_PATH="$S/clang" SWIFTPM_MODULECACHE_OVERRIDE="$S/modules"
mkdir -p "$S/tmp" "$S/js/apps" "$S/js/packages"
cp package.json package-lock.json tsconfig.base.json "$S/js/"
cp -R apps/relay "$S/js/apps/"
cp -R packages/protocol "$S/js/packages/"
(cd "$S/js" && npm ci --ignore-scripts --no-audit --no-fund \
  --workspace @prospero/protocol --workspace @prospero/relay --include-workspace-root && \
  node_modules/.bin/tsc --build packages/protocol apps/relay)
cargo build -p prosperod-rs --locked --bin prosperod-rs --example relay_fixture
apps/relay/bench/round3/build-phone.sh "$S"
```

The Rust profile here is debug. Use the same profile for all sides of
a comparison. For an optimized daemon, add `--release` and replace
`target/debug` below with `target/release`. The Swift kit is optimized.
For a baseline build from an earlier tree, carry over just the fixture
example, this bench directory and `apps/relay/bench/local.ts`. Use separate
scratch paths. Each executable and the relay source can be selected
independently. Keep the seed executable constant.

## Run

```sh
bench_phone() {
  python3 apps/relay/bench/round3/run.py --scratch "$S" \
    --daemon "$S/target/debug/prosperod-rs" --phone "$S/phone" \
    --seed-chat "$S/target/debug/examples/relay_fixture" \
    --relay "$S/js/apps/relay/bench/local.ts" "$@"
}
bench_phone --repeat 3 --out "$S/local.jsonl"
bench_phone --mode direct --repeat 3 --out "$S/direct.jsonl"
bench_phone --mode relay --delay 10 --floor-samples 100 --repeat 3 --out "$S/relay.jsonl"
for seed in 42 43 44; do
  bench_phone --delay 10 --jitter 4 --mbps 20 --loss .02 --seed "$seed" --out "$S/shape.jsonl"
done
bench_phone --samples 12 --actions stall drop restart wake directUp directDown --out "$S/faults.jsonl"
python3 apps/relay/bench/round3/summarize.py "$S"/*.jsonl
"$S/framing"
(cd "$S/js" && node apps/relay/bench/forwarding.mjs)
```

Use the [WireGuard fixture](../wireguard/README.md) to build `$S/wgbench`
and measure a raw UDP and a real encrypted hub echo. For the same application
workload over that hub, use

```sh
bench_phone --mode direct --wireguard "$S/wgbench" --delay 10 \
  --actions roam drop --repeat 3 --out "$S/hub.jsonl"
```

## QUIC and WireGuard on the same paths

Build the [sidecar](../../quic/README.md) with the dual-loopback adapter
for the address test. Build the Go fixture above once for both paths.
Use OpenSSL 3 for the local leaf. The Swift bench flag only enables that
pin on a loopback test URL. No system root is installed. Production wss
URLs always use normal certificate validation.

```sh
cargo build --manifest-path apps/relay/quic/Cargo.toml --release --locked --features bench-loopback
bench_quic() {
  bench_phone --mode relay --quic "$S/target/release/prospero-relay-quic" \
    --shaper "$S/wgbench" --openssl /opt/homebrew/bin/openssl "$@"
}
bench_wg() {
  bench_phone --mode direct --wireguard "$S/wgbench" "$@"
}
for seed in 42 43 44; do
  bench_quic --wait-quic --delay 10 --samples 80 --seed "$seed" --actions roam address drop --out "$S/q.jsonl"
  bench_wg --delay 10 --samples 80 --seed "$seed" --actions roam address drop --out "$S/wg.jsonl"
  for loss in .01 .03 .05; do
    set -- --delay 10 --jitter 3 --mbps 20 --loss "$loss" --seed "$seed" --samples 28 --actions
    bench_quic --wait-quic "$@" --out "$S/q-$loss.jsonl"
    bench_wg "$@" --out "$S/wg-$loss.jsonl"
  done
done
bench_quic --delay 10 --samples 12 --udp-blocked --actions upgrade drop
bench_quic --delay 10 --samples 12 --udp-blocked --actions autoUpgrade drop
bench_quic --delay 10 --samples 12 --wait-quic --actions loseWS address drop
bench_quic --delay 10 --samples 12 --wait-quic --actions blackhole
bench_quic --delay 10 --samples 12 --wait-quic --actions restart
bench_quic --delay 10 --samples 12 --wait-quic --actions outage
bench_wg --delay 10 --samples 12 --actions outage hubRestart
bench_quic --wait-quic --delay 10 --jitter 3 --mbps 20 --loss .03 --seed 45 --samples 12 --chat-echo --actions --out "$S/chat-q.jsonl"
bench_wg --delay 10 --jitter 3 --mbps 20 --loss .03 --seed 45 --samples 12 --chat-echo --actions --out "$S/chat-wg.jsonl"
python3 apps/relay/bench/round3/summarize.py "$S"/q*.jsonl "$S"/wg*.jsonl "$S"/chat-*.jsonl
```

Use `--probe-udp` in place of `--quic` and `--shaper` for an old WebSocket
relay with no UDP listener. Use `--wait-quic` only for three capable peers.
The harness records the first usable authenticated path as `cold` and waits
for the QUIC upgrade before recording `transportReady`. A workload fails
if the connection generation or negotiated transport changes at the
measurement boundaries. The local relay also checks the same admitted QUIC
stream is still present. The older [transport experiment](../transport/README.md)
only tests synthetic messages.

- `roam` changes the outer phone source port, `address` changes port and
  family from IPv4 to IPv6. Replies to retired mappings are dropped.
  Timings include the control command and one echo. Both must preserve
  the application session. These are NAT changes on loopback.
- `drop` cuts one admitted QUIC data leg or the WebSocket, leaving the
  other sockets alive. Inside WireGuard it cuts only the inner WebSocket.
  The driver publishes a marker to the PTY after the cut. The current phone
  checks the exact bytes when cursor resume is negotiated. `loseWS` first
  drops just the standby TCP path, then checks its replacement.
- `restart` kills Node and restarts the sidecar and Node. `hubRestart`
  replaces only the WireGuard hub, keeping its key, port and both endpoints.
  The relay timing ends at recovered output, the hub timing at the first
  echo. Inspect `rebootMs` separately.
- `--udp-blocked` suppresses all phone UDP from launch. `upgrade` unblocks
  and signals foreground. `autoUpgrade` leaves recovery to the heartbeat.
  Both require 16 ordered input bytes and QUIC, including time spent typing.
  `blackhole` drops live phone UDP and signals foreground. `outage` drops
  it for one second while one real key is in flight on either transport.

## Reading the numbers

- `auto` starts with a dead direct endpoint. `relay` supplies no direct
  addresses. `direct` uses the same phone and daemon without forwarding app
  data through the Node relay. In all cases the host control link is already
  up. `cold` starts before connect and ends at authenticated hello. `dropMs`
  ends when the client is online and sees output written during the drop.
  `dropEcho` is the following key. `restartMs` includes restarting the
  disposable Node process. `wake` blackholes the phone leg for five seconds
  and signals foreground. `directUp` restores the LAN address and signals
  wake, then `directDown` closes the direct socket.
- `terminal` ends at the first screen containing the fixture marker on
  reopening. `chat` includes decoding and grouping the last 400 of 600
  messages. `keys` runs from input to byte-identical echo in the terminal
  feed. `loaded` repeats that during 524,296 bytes on the second terminal.
  With `--chat-echo`, `chatEcho` also measures keys sent while waiting for
  chat. In this mode the chat time includes finishing the last echo.
  The slower the echoes, the fewer samples fit in either transfer. Always
  compare sample counts as well as percentiles.
  `stallInputMs` includes 100 ms to start output, then waits for 16 keys to
  reach the PTY before releasing the downlink. The full output must match.
- The Python shaper adds one configured delay per relay leg per direction.
  Direct TCP uses twice the delay in a single stage. A 10 ms delay means a
  nominal 40 ms RTT. Jitter is uniform per read. TCP loss is a seeded 80 ms
  ordered stall per read of up to 16 KiB. It models delayed retransmission.
  QUIC and WireGuard use identical Go queues to delay and drop real outer
  UDP datagrams. QUIC's TCP fallback still uses the Python shaper.
  These loss percentages describe different experiments. The simulator
  does not delay local TCP SYNs. The tunnel includes the inner TCP handshake.
  For clean relay runs, `--floor-samples` measures a 100-byte TCP echo over
  two identical proxy stages before each trial. `tcpFloor` captures timer
  wakeups and the socket round trip without any app or relay code.
- `--out` appends one JSON object per run. Use one file per configuration.
  `wire` has TCP payload counts by phase, endpoint and direction. Up is
  toward the relay or daemon. Counts include WebSocket headers, masking,
  ACK messages and any concurrent metadata, excluding TCP/IP headers.
  `keyBytes` sums the two TCP phone directions per key. `wireguard` and
  `udp` hold cumulative outer UDP payload counters. The summary reports
  their deltas as `wgPhoneBytesPerKey` and `udpPhoneBytesPerKey`.
  CPU and RSS readings are for Node alone, excluding the sidecar.
  Do not compare inner bytes to
  outer bytes as if they were at the same layer. `trace` records phase,
  relative milliseconds, endpoint, direction and chunk size only. Chunks
  can combine frames. `summarize.py` pools per-key times using nearest rank
  and takes medians of per-run metrics. The framing probe measures a Swift
  seal, open and equality check on prebuilt bytes. Run forwarding.mjs for
  process CPU and retained memory per additional socket.
