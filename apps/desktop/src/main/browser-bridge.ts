import { randomBytes, timingSafeEqual } from "node:crypto";
import { chmodSync, mkdirSync, renameSync, rmSync, writeFileSync } from "node:fs";
import http from "node:http";
import path from "node:path";
import type { BrowserActionName, BrowserActionRequest, BrowserActionResult, BrowserStateSnapshot } from "../shared/browser";

export type BrowserBridgeExecutor = {
  getState(): BrowserStateSnapshot;
  executeAgentAction(request: BrowserActionRequest, signal?: AbortSignal): Promise<BrowserActionResult>;
};

const VALID_ACTIONS = new Set<BrowserActionName>([
  "tabs",
  "open",
  "navigate",
  "new_tab",
  "select_tab",
  "close_tab",
  "back",
  "forward",
  "reload",
  "stop",
  "snapshot",
  "click",
  "type",
  "press",
  "scroll",
  "select",
  "wait",
  "screenshot",
  "console",
  "network",
  "eval",
  "handoff",
]);

const MAX_BODY_BYTES = 256 * 1024;

export class BrowserBridge {
  private server: http.Server | undefined;
  private token = randomBytes(32).toString("hex");
  private baseUrl: string | undefined;

  constructor(
    private executor: BrowserBridgeExecutor,
    private bridgeFilePath?: string,
  ) {}

  async start(): Promise<{ baseUrl: string; token: string }> {
    if (this.server && this.baseUrl) {
      return { baseUrl: this.baseUrl, token: this.token };
    }

    const server = http.createServer((req, res) => {
      void this.handleRequest(req, res);
    });
    this.server = server;

    await new Promise<void>((resolve, reject) => {
      server.once("error", reject);
      server.listen(0, "127.0.0.1", () => {
        server.off("error", reject);
        resolve();
      });
    });

    const address = server.address();
    if (!address || typeof address === "string") {
      throw new Error("Browser bridge failed to bind 127.0.0.1");
    }
    this.baseUrl = `http://127.0.0.1:${address.port}`;

    if (this.bridgeFilePath) {
      this.writeBridgeFile(this.baseUrl, this.token);
    }
    return { baseUrl: this.baseUrl, token: this.token };
  }

  async stop(): Promise<void> {
    if (this.bridgeFilePath) {
      try {
        rmSync(this.bridgeFilePath, { force: true });
      } catch {
        /* Ignore cleanup errors during shutdown. */
      }
    }
    const server = this.server;
    this.server = undefined;
    this.baseUrl = undefined;
    if (!server) return;
    await new Promise<void>((resolve) => {
      server.close(() => resolve());
    });
  }

  private writeBridgeFile(baseUrl: string, token: string): void {
    const file = this.bridgeFilePath!;
    mkdirSync(path.dirname(file), { recursive: true });
    const temp = `${file}.${process.pid}.tmp`;
    writeFileSync(
      temp,
      `${JSON.stringify({ version: 1, baseUrl, token, pid: process.pid }, null, 2)}\n`,
      { encoding: "utf8", mode: 0o600 },
    );
    chmodSync(temp, 0o600);
    renameSync(temp, file);
  }

  private authorized(req: http.IncomingMessage): boolean {
    const header = req.headers.authorization;
    if (!header || !header.startsWith("Bearer ")) return false;
    const provided = Buffer.from(header.slice("Bearer ".length).trim(), "utf8");
    const expected = Buffer.from(this.token, "utf8");
    if (provided.length !== expected.length) return false;
    return timingSafeEqual(provided, expected);
  }

  private sendJson(res: http.ServerResponse, status: number, body: unknown): void {
    if (res.writableEnded || res.destroyed) return;
    const payload = JSON.stringify(body);
    res.writeHead(status, {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
    });
    res.end(payload);
  }

  private async readJsonBody(req: http.IncomingMessage): Promise<Record<string, unknown>> {
    const chunks: Buffer[] = [];
    let total = 0;
    for await (const chunk of req) {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      total += buf.byteLength;
      if (total > MAX_BODY_BYTES) {
        throw new Error("Request body too large");
      }
      chunks.push(buf);
    }
    const raw = Buffer.concat(chunks).toString("utf8").trim();
    if (!raw) return {};
    const parsed: unknown = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new Error("Expected JSON object body");
    }
    return parsed as Record<string, unknown>;
  }

  private async handleRequest(req: http.IncomingMessage, res: http.ServerResponse): Promise<void> {
    if (!this.authorized(req)) {
      this.sendJson(res, 401, { ok: false, error: "Unauthorized" });
      return;
    }

    const url = req.url?.split("?")[0] ?? "/";
    if (req.method === "GET" && url === "/v1/health") {
      this.sendJson(res, 200, { ok: true, pid: process.pid });
      return;
    }

    if (req.method === "GET" && url === "/v1/state") {
      this.sendJson(res, 200, { ok: true, state: this.executor.getState() });
      return;
    }

    if (req.method === "POST" && url === "/v1/action") {
      const controller = new AbortController();
      const onClose = () => {
        if (!res.writableEnded) controller.abort();
      };
      res.once("close", onClose);
      try {
        const body = await this.readJsonBody(req);
        const action = body["action"];
        if (typeof action !== "string" || !VALID_ACTIONS.has(action as BrowserActionName)) {
          this.sendJson(res, 400, { ok: false, error: `Unsupported browser action: ${String(action)}` });
          return;
        }
        const params =
          body["params"] && typeof body["params"] === "object" && !Array.isArray(body["params"])
            ? (body["params"] as Record<string, unknown>)
            : {};
        const sessionId = typeof body["sessionId"] === "string" ? body["sessionId"] : undefined;
        const result = await this.executor.executeAgentAction(
          {
            action: action as BrowserActionName,
            params,
            ...(sessionId ? { sessionId } : {}),
          },
          controller.signal,
        );
        this.sendJson(res, 200, result);
      } catch (error) {
        this.sendJson(res, 400, {
          ok: false,
          error: error instanceof Error ? error.message : String(error),
        });
      } finally {
        res.off("close", onClose);
      }
      return;
    }

    this.sendJson(res, 404, { ok: false, error: "Not found" });
  }
}
