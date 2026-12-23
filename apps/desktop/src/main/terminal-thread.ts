import type { MessagePort, Worker } from "node:worker_threads";
import type { TerminalStreamState } from "../renderer/src/terminal-stream-controller";
import type { GhosttySurfaceUpdate, SurfaceOptions } from "./native-ghostty";

export type TransportCommand =
  | { kind: "open"; ticket: number; contentsId: number; sessionId: string; fontSize: number; family: string | undefined }
  | { kind: "update"; id: number; bounds: GhosttySurfaceUpdate }
  | { kind: "action"; id: number; action: "acquire" | "takeover" | "release" }
  | { kind: "close"; id: number }
  | { kind: "detach"; contentsId: number }
  | { kind: "stop" };

export type SurfaceCommand =
  | { kind: "create"; ticket: number; command: string; options: SurfaceOptions }
  | { kind: "update"; id: number; bounds: GhosttySurfaceUpdate }
  | { kind: "grid"; id: number; columns: number; rows: number }
  | { kind: "readOnly"; id: number; value: boolean }
  | { kind: "state"; id: number; state: TerminalStreamState }
  | { kind: "error"; id: number; message: string }
  | { kind: "destroy"; id: number };

// Keep requests, notifications and replies ordered on one port. Terminal bytes
// never travel through this channel. Both sides can service calls during open.
type Result = number | void;
type Packet<T> = { command: T; seq?: number } | { reply: number; value?: Result; error?: string };
export class TerminalThread<Out, In> {
  private seq = 0;
  private pending = new Map<number, { resolve(value: Result): void; reject(error: Error): void }>();

  constructor(private port: Worker | MessagePort, handle: (command: In) => Result | Promise<Result>) {
    port.on("message", async (packet: Packet<In>) => {
      if ("reply" in packet) {
        const call = this.pending.get(packet.reply);
        this.pending.delete(packet.reply);
        if (packet.error !== undefined) call?.reject(new Error(packet.error));
        else call?.resolve(packet.value);
        return;
      }
      try {
        const value = await handle(packet.command);
        if (packet.seq) port.postMessage({ reply: packet.seq, value });
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        if (packet.seq) port.postMessage({ reply: packet.seq, error: message });
        else console.error("Native terminal notification failed", message);
      }
    });
  }

  send(command: Out): void { this.port.postMessage({ command }); }

  call(command: Out): Promise<Result> {
    const seq = ++this.seq;
    return new Promise((resolve, reject) => {
      this.pending.set(seq, { resolve, reject });
      try { this.port.postMessage({ command, seq }); }
      catch (error) { this.pending.delete(seq); reject(error); }
    });
  }

  dispose(): void {
    this.port.removeAllListeners("message");
    for (const call of this.pending.values()) call.reject(new Error("Terminal thread stopped"));
    this.pending.clear();
  }
}
