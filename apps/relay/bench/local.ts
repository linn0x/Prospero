// Local-only fixture. Run with node --import tsx apps/relay/bench/local.ts [port].
// Exercise real control and forwarding paths without a database or remote credentials.
import { readConfig } from "../src/config.js";
import { createLogger } from "../src/log.js";
import { RelayServer } from "../src/relay.js";
import { MemoryEphemeralStore, MemoryRouteStore } from "../test/helpers.js";

const relay = new RelayServer({
  routes: new MemoryRouteStore(),
  ephemeral: new MemoryEphemeralStore(),
  config: { ...readConfig({ RELAY_QUIC_SOCKET: process.env.RELAY_QUIC_SOCKET }), host: "127.0.0.1", port: Number(process.argv[2] ?? 0) },
  logger: createLogger("silent"),
});
const port = await relay.listen();
console.log(JSON.stringify({ port }));

// Track continuity without logging session identifiers or credentials.
const seen = new WeakSet<object>();
let admissions = 0;
function active() {
  return [...relay["streams"].values()].filter(s => s.quic && s.ready && !s.closed);
}
// Exclude the traffic generator and shaping proxy from the process counters.
function sample() {
  const current = active();
  for (const s of current) if (!seen.has(s)) { seen.add(s); admissions++; }
  const { user, system } = process.cpuUsage();
  const { heapUsed, rss, arrayBuffers } = process.memoryUsage();
  return { user, system, heapUsed, rss, arrayBuffers, admissions, active: current.length };
}
process.on("SIGUSR2", () => console.log(JSON.stringify(sample())));
// Cut the admitted QUIC data leg alone. Keep the host, stores and WS
// fallback alive, exactly as for a broken phone socket.
process.on("SIGHUP", () => {
  const streams = active();
  for (const stream of streams) stream.client.terminate();
  console.log(JSON.stringify({ cut: streams.length }));
});
if (process.send) {
  process.on("message", (name) => {
    if (name === "gc") global.gc?.();
    process.send?.(sample());
  });
}
for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.once(signal, () => void relay.close().then(() => { if (process.connected) process.disconnect(); }));
}
