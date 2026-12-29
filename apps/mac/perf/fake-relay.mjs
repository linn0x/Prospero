// Stands in for a relay's client side: fake-relay.mjs <port> <address of the daemon's /ws>
import { createRequire } from "node:module";
const { WebSocket, WebSocketServer } = createRequire(new URL("../../relay/package.json", import.meta.url))("ws");
const [port, target] = process.argv.slice(2);
new WebSocketServer({ host: "127.0.0.1", port: Number(port), path: "/v1/client" }).on("connection", (client) => {
  client.once("message", (first) => {
    const open = JSON.parse(first), tell = (value) => client.send(JSON.stringify({ v: 1, ...value }));
    if (open.type !== "client.open" || open.token !== "relay-token-0123456789") { tell({ type: "error", code: "unauthorized", message: "no" }); return client.close(); }
    tell({ type: "client.status", status: "pending", streamId: "stream-0123456789", expiresAt: Date.now() + 9000 });
    const daemon = new WebSocket(target, { perMessageDeflate: false });
    daemon.on("open", () => {
      tell({ type: "stream.ready", streamId: "stream-0123456789" });
      // Like the real relay, preserve the opcode and never decode opaque bytes.
      client.on("message", (data, binary) => daemon.send(data, { binary }));
      daemon.on("message", (data, binary) => client.send(data, { binary }));
    });
    daemon.on("close", () => client.close()); client.on("close", () => daemon.close()); daemon.on("error", () => client.close());
  });
});
