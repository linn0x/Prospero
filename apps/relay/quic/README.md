# Optional QUIC relay

Use the sidecar when you can expose UDP on the **same hostname and port** as
the WebSocket relay, usually UDP 443. Keep TCP 443 for host control and
WebSocket data. The phone and Mac select the transport automatically. Existing
pairings, MySQL tables and Redis data stay in place.

## Deployment decision

- Run **one** sidecar beside the same Node relay that owns the route. The
  daemon uses the IP and port of its authenticated host WebSocket for UDP.
  The phone resolves the configured host independently. All published A and
  AAAA paths need to reach the right instance. A reverse proxy that only
  forwards HTTP upgrades can still serve TCP. Forward UDP separately, preserving
  the source address. A UDP load balancer needs QUIC connection ID affinity
  across address changes and the same route owner as the WebSocket service.
  A single listener avoids that coordination.
- Allow `X-Prospero-Quic: 1` on host upgrades through the reverse proxy.
  Keep existing source-IP sanitization and `X-Prospero-Greeting`. The host
  capability has no credentials. Stripping it leaves clients on WebSocket.
  This protocol uses TLS 1.3 and ALPN `prospero-relay-v1`. Give the UDP port
  to this listener exclusively. Do not also publish HTTP/3 there.
- Supply a publicly trusted certificate for the relay hostname. Apple uses
  platform trust and the Rust daemon uses its WebSocket trust roots. The
  production data connection has no private CA override or fixed leaf pin.
  The paired Mac identity is checked separately end to end. Disposable
  loopback benchmark pins must stay out of deployment.
- A live QUIC session and an overlapping WebSocket use separate leases.
  Size `MAX_STREAMS_PER_ROUTE` for both, allowing extra room for concurrent
  handoffs. With the default 8, four dual-transport phones fill a route.
  Both transports share the same connection and authentication rate limits.
  The sidecar caps open QUIC connections at 512, including pending handshakes.
  A pair uses two QUIC connections. This is a ceiling, not a capacity result.
- A blocked UDP path, unavailable sidecar or old peer leaves WebSocket
  available. A Node restart drops both transports. Restarting only the sidecar
  interrupts QUIC and leaves the fallback service running. Health endpoints
  on Node cover Node and its stores. Verify UDP separately with a real
  upgraded pair, a connection change and a blocked-UDP check on staging.

## Compose on Linux

The optional overlay adds a separate container on the public network. It
can reach Node only through the private socket. It has no database secrets.
Start with the [WebSocket deployment](../README.md) and add two absolute
directory paths to its host-local environment file.

```sh
RELAY_QUIC_RUNTIME=/run/prospero-quic
RELAY_QUIC_TLS=/etc/prospero-quic
```

Create both directories outside the checkout. Use mode 0700, owned by the
container UID for `node` and the sidecar (1000 by default, adjusted on the
host if user namespaces remap it). Provision the runtime directory on each
boot. The TLS directory holds only the files below, readable by the
sidecar with mode 0600. The example uses separate PEM files for the leaf,
one intermediate and the server key. The key output is unencrypted PKCS#8.
Protect this directory and any staging files as private key material.

```sh
umask 077
openssl x509 -in leaf.pem -outform DER -out "$RELAY_QUIC_TLS/leaf.der"
openssl x509 -in intermediate.pem -outform DER -out "$RELAY_QUIC_TLS/intermediate.der"
openssl pkcs8 -topk8 -nocrypt -in server.key -outform DER -out "$RELAY_QUIC_TLS/key.der"
```

Adapt the final certificate arguments in `compose.quic.yaml` if the chain
has a different number of intermediates, closest to the leaf first. Omit
the root. Automate certificate renewal separately. Caddy renewal alone
does not refresh these files. Replace the staged set and restart the QUIC
container after renewal. The binary reads the chain and key once at launch.

From the repository root, review the merged configuration and build the
matching Node and sidecar images before rollout. The default overlay maps
public UDP 443 to IPv4 UDP 8443 in the container. Check published address
families and client source IP preservation on the host before enabling it.

```sh
docker compose --env-file apps/relay/.env -f apps/relay/compose.yaml -f apps/relay/compose.quic.yaml config --quiet
docker compose --env-file apps/relay/.env -f apps/relay/compose.yaml -f apps/relay/compose.quic.yaml up -d --build
```

To revert, stop the `quic` service, remove its UDP publication and use
the base Compose file alone. Recreating the Node container disconnects
existing routes. Schedule that restart accordingly.

## Running without containers

Build from this directory with `cargo build --release --locked`. Run both
processes as the same unprivileged service user. Retain the resource and
core dump controls in the relay runbook. Give Node the environment variable
`RELAY_QUIC_SOCKET=/run/prospero-quic/relay.sock`. Use an absolute path
of at most 103 bytes in an owner-only 0700 directory. Node creates the
listener. The sidecar verifies its peer UID before transmitting credentials.
The invocation below assumes UDP forwarding from the public port to 8443.

```sh
target/release/prospero-relay-quic 0.0.0.0:8443 /run/prospero-quic/relay.sock \
  /etc/prospero-quic/leaf.der /etc/prospero-quic/key.der /etc/prospero-quic/intermediate.der
```

## Transport contract and tests

Quinn sends stateless Retry to an unvalidated address, supports validated
path migration and accepts no 0-RTT. Two client-opened bidirectional streams
start with a one-byte lane label, 0 for commands and interactive replies or
1 for bulk replies. Apple can also reserve idle stream ID 0 for the group.
Each subsequent record in either direction has a one-byte kind (0 text,
1 binary), a four-byte big-endian length and the payload. The first record
on lane 0 is a text `client.open` or `stream.accept` of at most 4096 bytes.
The sidecar selects the corresponding private WebSocket and passes the
validated initial UDP source IP for rate limiting. Public headers cannot
mark a client or data socket as a QUIC peer.

Node issues a QUIC offer only to a capable host for a QUIC client. It
checks transport agreement, redeems the one-use ticket and sends both
ready frames. Only then does the sidecar bridge application data. Binary
records retain the lane byte, checked against the receiving stream and
bound to the end-to-end channel's independent counters. The 16 MiB frame
limit includes this byte. Both network writers have bounded queues and
a shared 32 MiB budget. A stalled or malformed connection closes the pair.
The local WebSocket, encryption work, QUIC congestion window and CPU are
still shared resources.

Run `cargo test --locked` with OpenSSL on PATH for local TLS, framing,
backpressure and close checks. `cargo test --locked --features bench-loopback`
also changes the UDP source between IPv4 and IPv6 loopback. This feature
is excluded from the production build. The Node tests cover credentials,
tickets, revocation, private listener isolation and crash recovery.
