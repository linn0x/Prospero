# QUIC stream isolation experiment

Run from this directory with Rust stable (1.87+), OpenSSL and an absolute
scratch path. Cargo needs the locked dependencies, then works offline.
Each invocation makes a disposable localhost certificate and key. The client
trusts only this certificate. All sockets bind to IPv4 loopback.

```sh
export CARGO_TARGET_DIR="$SCRATCH/target" TMPDIR="$SCRATCH/tmp"
mkdir -p "$CARGO_TARGET_DIR" "$TMPDIR"
for seed in 45 46 47; do
  ./run.sh 160 20 "$seed" > "$SCRATCH/loss$seed.jsonl" || exit 1
done
```

Arguments are key count, combined delay in milliseconds **one way** across
the hub, and a nonzero seed. Even seeds test ordered first, odd seeds split
first. Both layouts run Quinn with TLS 1.3 through the same opaque userspace
UDP forwarder. In ordered mode the server writes key echoes and background
output to one stream. In split mode key echoes have a higher-priority
stream of their own. The client checks both sequences and contents.

Each run emits eight JSON lines. Percentiles use nearest rank.

* `rawUdpMs` times 30 round trips of dummy bytes through the same delay
  queue. This includes socket, scheduler and timer costs.
* `oneDrop` alternates layouts on one connection, 16 trials each.
  The hub drops one large downstream datagram before the key is sent.
  `splitBeforeBulk` counts split trials where the echo arrived before
  recovery of that record. With only 16 samples p95 and p99 are maxima.
* Six load trials feature a 64-byte key every 30 ms and 1024 bytes of bulk
  every 6 ms (810 records at 160 keys). `idleMs` times 20 unloaded echoes.
  `echoMs` times each key from submission through receipt during the load.
  `clean` drops nothing. `bulk` samples 1 in 32 downstream UDP datagrams
  at least 1024 bytes long. `mixed` samples 1 in 64 in either direction.
  Both layouts use the same seeded sampler. Packetization, coalescing and
  retransmissions can change the sample counts. `drops` counts injected
  loss, `serverLost` counts QUIC's own loss detections. UDP bytes and
  packets count both directions once at the hub before dropping, excluding
  IP/UDP headers.

Each load trial uses a fresh server and records `setup` without packet loss.
`coldHandshakeMs` times client establishment. `coldProbeMs` includes that
handshake and the first echo. `resumeProbeMs` times an accepted ticket-based
early probe and its reply on a new connection. Only a constant, harmless
query is allowed as replayable early data. `roamProbeMs` starts at socket
rebind on that connection and ends at the next echo. The hub changes its
outbound port and the test checks the server saw that address change.

This isolates transport behavior. The application handshake, real network
switch, NAT traversal and production relay are outside the experiment.
Independent streams still share packets, congestion control, CPU and socket
queues. Run on a quiet host and compare several seeds. No transport changes
are enabled in the apps by this benchmark.
