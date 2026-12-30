// Loopback-only fixture for remoteRouteSwitch in ProsperoKitTests. Leave the
// relay leg slow enough for several terminal writes to be in flight at once.
import { createRequire } from "node:module";
import { once } from "node:events";
import { readFileSync, writeFileSync } from "node:fs";
const { WebSocket, WebSocketServer } = createRequire(new URL("../../relay/package.json", import.meta.url))("ws");
const host = "127.0.0.1", daemon = `ws://${host}:${Number(process.argv[2])}/ws`;
const mode = () => readFileSync("route", "utf8");
const relay = new WebSocketServer({ host, port: 0, path: "/v1/client" });
const direct = new WebSocketServer({ host, port: 0, path: "/ws" });

function pipe(client, first, delay) {
  const peer = new WebSocket(daemon);
  function forward(a, b) {
    a.on("message", (data, binary) => setTimeout(() => {
      if (b.readyState === WebSocket.OPEN) b.send(data, { binary });
    }, delay));
    // Keep the daemon's close behind its encrypted answer. A phone drop,
    // by contrast, abandons writes that never reached the daemon.
    a.on("close", () => {
      if (a === peer) setTimeout(() => b.close(), delay);
      else b.terminate();
    });
    a.on("error", () => b.terminate());
  }
  peer.on("error", () => client.terminate());
  peer.once("open", () => {
    if (client.readyState !== WebSocket.OPEN) return peer.terminate();
    forward(client, peer);
    forward(peer, client);
    if (first) peer.send(first.toString());
    else client.send(JSON.stringify({ type: "stream.ready", v: 1, streamId: "fixture" }));
  });
}

relay.on("connection", client => {
  client.on("error", () => client.terminate());
  client.ping();
  client.once("message", first => {
    const open = JSON.parse(first.toString());
    if (open.type !== "client.open" || open.token !== "fixture-token") return client.terminate();
    pipe(client, null, 45);
  });
});
direct.on("connection", client => client.once("message", first => {
  if (mode() === "wrong") {
    client.send(JSON.stringify({ v: 16, cv: 1, seph: Buffer.alloc(32, 7).toString("base64"), p: "" }));
    writeFileSync("probed", "yes");
  } else if (mode() === "direct") pipe(client, first, 0);
}));
let last;
setInterval(() => {
  const next = mode();
  if (next === last) return;
  last = next;
  if (next === "disconnect") for (const client of direct.clients) client.terminate();
  if (next === "drop") for (const client of relay.clients) client.terminate();
  if (next === "wrong") for (const client of relay.clients) {
    client.ping("check");
    client.pong();
  }
}, 10);
await Promise.all([once(relay, "listening"), once(direct, "listening")]);
writeFileSync("ports", [relay.address().port, direct.address().port].join(" "));
