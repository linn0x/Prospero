// node apps/relay/bench/forwarding.mjs
// Measure RelayServer separately from the traffic generator. All addresses are loopback.
import assert from "node:assert/strict";
import { fork } from "node:child_process";
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { setTimeout as sleep } from "node:timers/promises";
import { WebSocket } from "ws";
import { deriveRelayDeviceCredentialDigest, deriveRelayRouteId } from "@prospero/protocol";

const child = fork(new URL("local.ts", import.meta.url), [], {
  execArgv: ["--expose-gc", "--import", "tsx"], stdio: ["ignore", "pipe", "inherit", "ipc"],
});
const sockets = new Set();
const opaque = (bytes) => randomBytes(bytes).toString("base64url");
const deadline = setTimeout(() => {
  child.kill("SIGTERM");
  throw new Error("forwarding benchmark timed out");
}, 30_000);
async function sample(gc = false) {
  const result = once(child, "message");
  child.send(gc ? "gc" : "stats");
  return (await result)[0];
}
const cpu = (start, end) => end.user + end.system - start.user - start.system;
const send = (ws, message) => ws.send(JSON.stringify({ v: 1, ...message }));
function control(ws, type) {
  return new Promise((resolve, reject) => {
    const closed = () => reject(new Error(`closed before ${type}`));
    const receive = (raw) => {
      const data = JSON.parse(raw);
      if (data.type === "error") reject(new Error(data.code));
      if (data.type !== type) return;
      ws.off("message", receive).off("close", closed);
      resolve(data);
    };
    ws.on("message", receive).once("close", closed);
  });
}

async function pair(port) {
  async function open(path) {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/v1/${path}`, { perMessageDeflate: false });
    sockets.add(ws);
    await once(ws, "open");
    return ws;
  }
  const hostSecret = opaque(32), routeId = deriveRelayRouteId(hostSecret);
  const deviceId = opaque(16), token = opaque(32);
  const host = await open("host");
  send(host, { routeId, hostSecret });
  send(host, { type: "host.device-sync", generation: 1,
    credentials: [{ deviceId, credentialDigest: deriveRelayDeviceCredentialDigest(token) }] });
  await control(host, "host.ready");
  const client = await open("client");
  const ready = control(client, "stream.ready");
  send(client, { type: "client.open", routeId, deviceId, token });
  const { streamId, ticket } = await control(host, "stream.offer");
  const stream = await open("stream");
  send(stream, { type: "stream.accept", streamId, ticket });
  await Promise.all([ready, control(stream, "stream.ready")]);
  return { client, stream };
}

async function load(pairs, frames) {
  const bytes = randomBytes(256);
  const start = await sample(), t = performance.now();
  await Promise.all(pairs.map(async ({ client, stream }) => {
    let n = 0;
    const done = new Promise((resolve) => {
      function receive(data, binary) {
        assert(binary && data.equals(bytes));
        if (++n === frames) { client.off("message", receive); resolve(); }
      }
      client.on("message", receive);
    });
    for (let j = 0; j < frames; j++) stream.send(bytes);
    await done;
  }));
  const ms = performance.now() - t;
  const total = frames * pairs.length;
  return { frames: total, ms, cpuUsPerFrame: cpu(start, await sample()) / total };
}

async function rtt({ client, stream }) {
  const samples = [];
  const echo = (data, binary) => stream.send(data, { binary });
  stream.on("message", echo);
  for (let i = 0; i < 512; i++) {
    const packet = i % 2 === 0 ? randomBytes(64) : opaque(48);
    const t = performance.now();
    client.send(packet);
    const [data, binary] = await once(client, "message");
    samples.push(performance.now() - t);
    assert(binary === Buffer.isBuffer(packet) && data.equals(Buffer.from(packet)));
  }
  stream.off("message", echo);
  samples.sort((a, b) => a - b);
  const percentile = (p) => samples[Math.ceil(samples.length * p / 100) - 1];
  return { p50: percentile(50), p95: percentile(95), p99: percentile(99) };
}

async function stalled({ client, stream }) {
  const total = 768, size = 64 * 1024;
  let sent = 0, received = 0, closeCode, probeMs = null;
  stream.once("close", (code) => { closeCode = code; });
  client.on("message", (data, binary) => {
    assert(binary && data.length === size && data.readUInt32BE() === received++);
  });
  client.pause();
  const start = await sample(true);
  const producer = (async () => {
    while (sent < total && stream.readyState === WebSocket.OPEN) {
      if (stream.bufferedAmount > 1024 * 1024) { await sleep(1); continue; }
      const bytes = Buffer.alloc(size, 0xcd);
      bytes.writeUInt32BE(sent++);
      stream.send(bytes);
    }
  })();
  await sleep(700);
  const blocked = await sample(true);
  const t = performance.now();
  stream.once("message", (bytes, binary) => {
    assert(binary && bytes.equals(Buffer.from([0xff, 3])));
    probeMs = performance.now() - t;
  });
  client.send(Buffer.from([0xff, 3]));
  await sleep(200);
  const reverseBeforeDrain = probeMs !== null;
  client.resume();
  await producer;
  while (received < total && client.readyState === WebSocket.OPEN) await sleep(10);
  return { total, sent, received, closeCode, reverseBeforeDrain, probeMs, retainedBufferBytes: blocked.arrayBuffers - start.arrayBuffers };
}

try {
  const { port } = JSON.parse((await once(child.stdout, "data"))[0]);
  const pairs = [];
  async function addBatch() {
    pairs.push(...await Promise.all(Array.from({ length: 16 }, () => pair(port))));
  }
  await addBatch();
  await load(pairs, 128);
  const start = await sample(true);
  for (let i = 0; i < 8; i++) await addBatch();
  const end = await sample(true);
  const addedSockets = 128 * 3; // one host control, one stream, one client per route
  const setup = { addedSockets, cpuUsPerSocket: cpu(start, end) / addedSockets,
    heapBytesPerSocket: (end.heapUsed - start.heapUsed) / addedSockets,
    rssDeltaBytesPerSocket: (end.rss - start.rss) / addedSockets };
  const rttMs = await rtt(pairs[0]);
  const traffic = [];
  for (let i = 0; i < 3; i++) traffic.push(await load(pairs, 256));
  const stall = await stalled(pairs[0]);
  console.log(JSON.stringify({ node: process.version, setup, rttMs, traffic, stall }));
  if (!stall.reverseBeforeDrain || stall.received !== stall.total || stall.closeCode) process.exitCode = 1;
} finally {
  clearTimeout(deadline);
  for (const ws of sockets) ws.terminate();
  child.kill("SIGTERM");
}
