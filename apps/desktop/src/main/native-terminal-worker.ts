import { parentPort, workerData } from "node:worker_threads";
import { TERMINAL_STREAM_V1_CAPABILITY } from "../shared/terminal-stream";
import { NativeGhosttyManager, type NativeGhosttyAddon } from "./native-ghostty";
import { RustClient } from "./rust-client";
import { TerminalThread, type SurfaceCommand, type TransportCommand } from "./terminal-thread";

if (!parentPort) throw new Error("Terminal worker requires a parent");
const { baseUrl, token, appPath, bundle } = workerData;
if (bundle) process.env["PROSPERO_NATIVE_GHOSTTY_DIR"] = bundle;
const client = new RustClient(baseUrl, token);
const host = new TerminalThread<SurfaceCommand, TransportCommand>(parentPort, dispatch);

// Only AppKit operations cross back to the main thread.
const surfaces: NativeGhosttyAddon = {
  initialize() {},
  create() { throw new Error("Use the asynchronous surface target"); },
  update(id, bounds) { host.send({ kind: "update", id, bounds }); },
  destroy(id) { host.send({ kind: "destroy", id }); },
  setReadOnly(id, value) { host.send({ kind: "readOnly", id, value }); },
  async setGrid(id, columns, rows) { await host.call({ kind: "grid", id, columns, rows }); },
};

const manager = new NativeGhosttyManager(
  appPath, id => client.createTerminalStreamSocket(id),
  async id => (await client.health()).capabilities.includes(TERMINAL_STREAM_V1_CAPABILITY)
    && (await client.terminalStreamCapabilities(id)).supported,
  (id, state) => host.send({ kind: "state", id, state }),
  (id, message) => host.send({ kind: "error", id, message }),
  () => {}, () => {}, () => false, undefined, surfaces,
  id => client.terminalSnapshot(id, AbortSignal.timeout(5000)),
);

function dispatch(cmd: TransportCommand): void | Promise<number | void> {
  switch (cmd.kind) {
    case "open": return manager.open({
      alive: () => true,
      async create(command, options) {
        const id = await host.call({ kind: "create", ticket: cmd.ticket, command, options });
        if (!id) throw new Error("Native surface was not created");
        return id;
      },
    }, cmd.contentsId, cmd.sessionId, cmd.fontSize, cmd.family);
    case "update": return manager.update(cmd.id, cmd.bounds);
    case "action": return manager.action(cmd.id, cmd.action);
    case "close": return manager.close(cmd.id);
    case "detach": return manager.closeAllForContents(cmd.contentsId);
    case "stop":
      manager.closeAll();
      host.dispose();
      parentPort?.close();
  }
}
