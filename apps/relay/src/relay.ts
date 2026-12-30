import { createServer, type IncomingMessage, type Server, type ServerResponse } from "node:http";
import { randomUUID, timingSafeEqual } from "node:crypto";
import { lstatSync, unlinkSync } from "node:fs";
import { dirname, isAbsolute } from "node:path";
import { createConnection, isIP, type AddressInfo, type Socket } from "node:net";
import type { Duplex } from "node:stream";
import {
  MAX_RELAY_CONTROL_FRAME_BYTES,
  MAX_RELAY_DATA_FRAME_BYTES,
  RELAY_CLIENT_PATH,
  RELAY_HOST_PATH,
  RELAY_PROTOCOL_VERSION,
  RELAY_STREAM_PATH,
  parseRelayClientControlMessage,
  parseRelayHostAuthentication,
  parseRelayHostControlMessage,
  parseRelayStreamControlMessage,
  type RelayErrorCode,
} from "@prospero/protocol";
import type { Logger } from "pino";
import { WebSocket, WebSocketServer } from "ws";
import { equalCredentialDigest, opaqueLogId, randomOpaque, routeIdMatchesHostSecret } from "./crypto.js";
import type { RelayConfig } from "./config.js";
import { RelayMetrics } from "./metrics.js";
import { SnapshotGenerationError, type EphemeralStore, type RouteStore, type SnapshotCredential } from "./store.js";
import type { AuthenticatedDevice, DeviceRecord, RelayEvent, StreamTicket } from "./types.js";

const BACKPRESSURE_LIMIT_BYTES = 32 * 1024 * 1024;
const PAUSE_BYTES = 256 * 1024;
const RESUME_BYTES = 64 * 1024;
const STALLED_MS = 30_000;
const OFFLINE_CLEANUP_MS = 30 * 24 * 60 * 60 * 1000;
const STREAM_LEASE_TTL_MS = 60_000;
const DEFAULT_SHUTDOWN_GRACE_MS = 5_000;
const MAX_PRESENCE_REPAIR_ATTEMPTS = 3;
type Endpoint = "host" | "client" | "stream";
type Data = Buffer | ArrayBuffer | Buffer[];

interface HostConnection {
  id: string;
  quic: boolean;
  routeId: string;
  ws: WebSocket;
  generation: number | null;
  online: boolean;
  readySent: boolean;
  syncing: boolean;
  closed: boolean;
  lastHeartbeat: number;
  heartbeatWatch?: NodeJS.Timeout;
  readyTimeout: NodeJS.Timeout;
  controlChain: Promise<void>;
  /** The most recently persisted snapshot, used only to repair a stale cache write. */
  cacheSnapshot?: { devices: DeviceRecord[]; disabledAt: Date | null };
  authenticatedMetric: boolean;
}

interface StreamConnection {
  id: string;
  quic: boolean;
  routeId: string;
  clientDeviceId: string;
  hostConnectionId: string;
  client: WebSocket;
  greeting?: true | Data;
  host?: WebSocket;
  ready: boolean;
  timeout: NodeJS.Timeout;
  ticket: string;
  leaseId: string;
  leaseWatch: NodeJS.Timeout;
  closed: boolean;
  clientMetric: boolean;
  hostMetric: boolean;
}

interface RelayDependencies {
  routes: RouteStore;
  ephemeral: EphemeralStore;
  config: RelayConfig;
  logger: Logger;
  metrics?: RelayMetrics;
  /** Test-only/in-process override; production intentionally keeps a five-second grace period. */
  shutdownGraceMs?: number;
}

function bytesOf(data: Data): number { return Buffer.isBuffer(data) ? data.length : data instanceof ArrayBuffer ? data.byteLength : data.reduce((sum, part) => sum + part.length, 0); }
function safeJson(data: Data): unknown { return JSON.parse((Buffer.isBuffer(data) ? data : data instanceof ArrayBuffer ? Buffer.from(data) : Buffer.concat(data)).toString("utf8")) as unknown; }
function normalizedIp(address: string | undefined): string | undefined {
  if (address === undefined) return undefined;
  const ip = address.replace(/^::ffff:/, "");
  return isIP(ip) === 0 ? undefined : ip;
}
function sourceIp(request: IncomingMessage, trustedProxyIps: readonly string[] = []): string {
  const peer = normalizedIp(request.socket.remoteAddress);
  // Do not trust X-Forwarded-For: a direct caller controls it and it would
  // otherwise both bypass rate limits and enter an auth-failure log. Caddy
  // strips that header and writes this dedicated one after a fixed trusted
  // proxy address has been configured.
  const forwarded = request.headers["x-prospero-source-ip"];
  const claimed = typeof forwarded === "string" ? normalizedIp(forwarded) : undefined;
  return peer !== undefined && trustedProxyIps.includes(peer) && claimed !== undefined ? claimed : peer ?? "unknown";
}
function isInternal(address: string | undefined): boolean { const ip = normalizedIp(address); return ip !== undefined && (ip === "127.0.0.1" || ip === "::1" || ip.startsWith("10.") || ip.startsWith("192.168.") || /^172\.(1[6-9]|2\d|3[01])\./.test(ip)); }
function isOpen(ws: WebSocket | undefined): ws is WebSocket { return ws !== undefined && ws.readyState === WebSocket.OPEN; }
function errorKind(error: unknown): string { return error instanceof Error ? error.name : "unknown"; }
function closeCodeForSocketError(error: unknown): number {
  return error instanceof RangeError && /max payload size exceeded/i.test(error.message) ? 1009 : 1013;
}

// An abrupt Node exit leaves a filesystem socket behind. Clean up only
// our own refused socket in the already-checked private directory. Never
// replace a file, symlink, live listener or concurrently replaced socket.
async function clearStaleSocket(path: string): Promise<void> {
  const old = lstatSync(path, { throwIfNoEntry: false, bigint: true });
  if (old === undefined) return;
  if (!old.isSocket() || Number(old.uid) !== process.geteuid?.()) throw new Error("invalid RELAY_QUIC_SOCKET");
  const refused = await new Promise<boolean>((resolve) => {
    const probe = createConnection(path);
    probe.setTimeout(500);
    probe.once("connect", () => { probe.destroy(); resolve(false); });
    probe.once("timeout", () => { probe.destroy(); resolve(false); });
    probe.once("error", (error: NodeJS.ErrnoException) => resolve(error.code === "ECONNREFUSED"));
  });
  if (!refused) throw new Error("RELAY_QUIC_SOCKET already in use");
  const current = lstatSync(path, { throwIfNoEntry: false, bigint: true });
  if (current?.isSocket() && current.dev === old.dev && current.ino === old.ino && current.ctimeNs === old.ctimeNs) unlinkSync(path);
}

export class RelayServer {
  private readonly routes: RouteStore;
  private readonly ephemeral: EphemeralStore;
  private readonly config: RelayConfig;
  private readonly logger: Logger;
  readonly metrics: RelayMetrics;
  private readonly http: Server;
  private sidecar?: Server;
  // This marker can only be set by the Unix listener, never by a header
  // on the public WebSocket server, even behind a trusted reverse proxy.
  private readonly quicPeers = new WeakMap<IncomingMessage, string>();
  private readonly shutdownGraceMs: number;
  // trackSocket already handles shutdown for all three endpoints.
  private readonly hostWss = new WebSocketServer({ noServer: true, clientTracking: false, perMessageDeflate: false, maxPayload: MAX_RELAY_DATA_FRAME_BYTES });
  private readonly clientWss = new WebSocketServer({ noServer: true, clientTracking: false, perMessageDeflate: false, maxPayload: MAX_RELAY_DATA_FRAME_BYTES });
  private readonly streamWss = new WebSocketServer({ noServer: true, clientTracking: false, perMessageDeflate: false, maxPayload: MAX_RELAY_DATA_FRAME_BYTES });
  private readonly hosts = new Map<string, HostConnection>();
  private readonly streams = new Map<string, StreamConnection>();
  private readonly paused = new Map<WebSocket, NodeJS.Timeout>();
  /** A stale presence write landed while the newest host was still syncing. */
  private readonly pendingPresenceRepairs = new Set<string>();
  private readonly sockets = new Map<WebSocket, Socket>();
  /** Every TCP connection, including HTTP keep-alives and delayed upgrades. */
  private readonly tcpSockets = new Set<Socket>();
  /** Sockets waiting for asynchronous admission before handleUpgrade(). */
  private readonly upgradingSockets = new Set<Duplex>();
  private stopping = false;
  private closePromise: Promise<void> | undefined;
  private unsubscribe: (() => Promise<void>) | undefined;
  private cleanupTimer: NodeJS.Timeout | undefined;
  /** Wakes graceful shutdown when the last upgraded socket actually closes. */
  private shutdownDrain: (() => void) | undefined;

  constructor(deps: RelayDependencies) {
    this.routes = deps.routes; this.ephemeral = deps.ephemeral; this.config = deps.config; this.logger = deps.logger; this.metrics = deps.metrics ?? new RelayMetrics();
    this.shutdownGraceMs = deps.shutdownGraceMs ?? DEFAULT_SHUTDOWN_GRACE_MS;
    this.http = createServer((request, response) => this.handleHttp(request, response));
    this.http.on("connection", (socket) => this.trackTcpSocket(socket));
    this.http.on("upgrade", (request, socket, head) => this.handleUpgrade(request, socket, head));
    this.hostWss.on("connection", (ws, request) => { this.trackSocket(ws, request.socket); this.handleHost(ws, request); });
    this.clientWss.on("connection", (ws, request) => { this.trackSocket(ws, request.socket); this.handleClient(ws, request); });
    this.streamWss.on("connection", (ws, request) => { this.trackSocket(ws, request.socket); this.handleStream(ws, request); });
  }

  async listen(): Promise<number> {
    await this.requireDependencies();
    try {
      this.unsubscribe = await this.ephemeral.subscribe((event) => this.applyEvent(event));
      this.cleanupTimer = setInterval(() => void this.runCleanup(), this.config.cleanupIntervalMs).unref();
      if (this.config.quicSocket !== undefined) await this.listenForQuic(this.config.quicSocket);
      await new Promise<void>((resolve, reject) => { this.http.once("error", reject); this.http.listen(this.config.port, this.config.host, () => { this.http.off("error", reject); resolve(); }); });
      const address = this.address();
      if (address === undefined) throw new Error("relay did not bind TCP");
      this.logger.info({ event: "relay.listening", port: address.port }, "relay listening");
      return address.port;
    } catch (error) {
      await this.closeHttpWithDeadline();
      if (this.cleanupTimer !== undefined) clearInterval(this.cleanupTimer);
      this.cleanupTimer = undefined;
      const unsubscribe = this.unsubscribe;
      this.unsubscribe = undefined;
      await unsubscribe?.().catch(() => undefined);
      throw error;
    }
  }

  private async listenForQuic(path: string): Promise<void> {
    const dir = lstatSync(dirname(path));
    if (!isAbsolute(path) || Buffer.byteLength(path) > 103 || !dir.isDirectory() || dir.uid !== process.geteuid?.() || (dir.mode & 0o777) !== 0o700) {
      throw new Error("RELAY_QUIC_SOCKET requires a short absolute path in a private 0700 directory");
    }
    await clearStaleSocket(path);
    const server = this.sidecar = createServer((_request, response) => response.writeHead(404).end());
    server.on("connection", (socket) => this.trackTcpSocket(socket));
    server.on("upgrade", (request, socket, head) => {
      const source = request.headers["x-prospero-source-ip"];
      const ip = typeof source === "string" ? normalizedIp(source) : undefined;
      if (ip === undefined || (request.url !== RELAY_CLIENT_PATH && request.url !== RELAY_STREAM_PATH)) { socket.destroy(); return; }
      this.quicPeers.set(request, ip);
      this.handleUpgrade(request, socket, head);
    });
    await new Promise<void>((resolve, reject) => {
      server.once("error", reject);
      server.listen(path, () => { server.off("error", reject); resolve(); });
    });
  }

  private peerIp(request: IncomingMessage): string {
    return this.quicPeers.get(request) ?? sourceIp(request, this.config.trustedProxyIps);
  }

  async close(): Promise<void> {
    if (this.closePromise !== undefined) return this.closePromise;
    this.stopping = true;
    this.closePromise = (async () => {
      if (this.cleanupTimer !== undefined) clearInterval(this.cleanupTimer);
      for (const host of this.hosts.values()) this.closeSocket(host.ws, 1012, "relay shutdown");
      for (const stream of this.streams.values()) this.closeStream(stream, 1012, "relay shutdown");
      for (const socket of this.sockets.keys()) this.closeSocket(socket, 1012, "relay shutdown");
      await this.closeHttpWithDeadline();
      await this.unsubscribe?.(); this.unsubscribe = undefined;
    })();
    return this.closePromise;
  }

  address(): AddressInfo | undefined { const address = this.http.address(); return address !== null && typeof address !== "string" ? address : undefined; }
  private async requireDependencies(): Promise<void> { await Promise.all([this.routes.ping(), this.ephemeral.ping()]); }
  private async checkDependencies(): Promise<boolean> {
    try {
      await this.requireDependencies();
      return true;
    } catch (error) {
      this.logger.warn({ event: "relay.dependency_unavailable", error: errorKind(error) }, "relay dependency unavailable");
      return false;
    }
  }
  private async ready(): Promise<boolean> {
    if (await this.checkDependencies()) return true;
    // Dependency health is global, but fail-closed state is route scoped: do
    // not leave any authenticated host advertising an online route after a
    // Redis/MySQL probe has failed.
    this.failAllRoutes("dependency health check failed");
    return false;
  }

  private handleHttp(request: IncomingMessage, response: ServerResponse): void {
    const url = new URL(request.url ?? "/", "http://relay.invalid");
    // Health and metrics do not have query parameters. Rejecting them avoids
    // accidentally preserving a copied credential in an outer access log.
    if (url.search !== "") { response.writeHead(400).end(); return; }
    const path = url.pathname;
    if (request.method !== "GET") { response.writeHead(405).end(); return; }
    if (path === "/health/live") { response.writeHead(200, { "content-type": "application/json", "cache-control": "no-store" }).end('{"status":"live"}'); return; }
    if (path === "/health/ready") {
      void this.ready()
        .then((ready) => response.writeHead(ready ? 200 : 503, { "content-type": "application/json", "cache-control": "no-store" }).end(ready ? '{"status":"ready"}' : '{"status":"unavailable"}'))
        .catch(() => response.writeHead(503, { "content-type": "application/json", "cache-control": "no-store" }).end('{"status":"unavailable"}'));
      return;
    }
    if (path === "/metrics") {
      const auth = request.headers.authorization;
      const value = typeof auth === "string" && auth.startsWith("Bearer ") ? auth.slice(7) : "";
      const tokenOk = this.config.metricsToken !== undefined && value.length === this.config.metricsToken.length && timingSafeEqual(Buffer.from(value), Buffer.from(this.config.metricsToken));
      if (!tokenOk && (this.config.metricsToken !== undefined || this.config.metricsInternalOnly === false || !isInternal(request.socket.remoteAddress))) { response.writeHead(403).end(); return; }
      void this.metrics.registry.metrics()
        .then((body) => response.writeHead(200, { "content-type": this.metrics.registry.contentType, "cache-control": "no-store" }).end(body))
        .catch((error: unknown) => {
          this.logger.warn({ event: "relay.metrics_failed", error: errorKind(error) }, "metrics scrape failed");
          response.writeHead(503).end();
        });
      return;
    }
    response.writeHead(404).end();
  }

  private handleUpgrade(request: IncomingMessage, socket: Duplex, head: Buffer): void {
    if (this.stopping) { socket.destroy(); return; }
    this.upgradingSockets.add(socket);
    const closed = () => { this.upgradingSockets.delete(socket); this.shutdownDrain?.(); };
    socket.once("close", closed);
    const discard = () => { socket.off("close", closed); this.upgradingSockets.delete(socket); };
    const url = new URL(request.url ?? "/", "http://relay.invalid");
    // Query strings are never part of relay endpoint identity. Reject them
    // rather than silently allowing a ticket to be leaked through an URL or an
    // access log and then duplicated in the first control frame.
    if (url.search !== "") { discard(); socket.write("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n"); socket.destroy(); return; }
    const path = url.pathname;
    const server = path === RELAY_HOST_PATH ? this.hostWss : path === RELAY_CLIENT_PATH ? this.clientWss : path === RELAY_STREAM_PATH ? this.streamWss : undefined;
    if (server === undefined) { discard(); socket.write("HTTP/1.1 404 Not Found\r\nConnection: close\r\n\r\n"); socket.destroy(); return; }
    void this.allowConnection(this.peerIp(request)).then((allowed) => {
      // Admission is asynchronous. Shutdown may have begun after the TCP
      // connection was accepted but before Redis answered; never upgrade it.
      if (this.stopping || socket.destroyed) { discard(); socket.destroy(); return; }
      if (!allowed) { discard(); socket.write("HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\n\r\n"); socket.destroy(); return; }
      try { server.handleUpgrade(request, socket, head, (ws) => { discard(); server.emit("connection", ws, request); }); }
      catch { discard(); socket.destroy(); }
    }).catch(() => { discard(); if (!socket.destroyed) { socket.write("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n"); socket.destroy(); } });
  }

  private async allowConnection(ip: string): Promise<boolean> { const verdict = await this.ephemeral.consumeRateLimit(`connection:${ip}`, this.config.connectionRatePerMinute, 60); if (!verdict.allowed) this.metrics.rateLimited.inc({ scope: "connection" }); return verdict.allowed; }
  private async allowAuth(endpoint: Endpoint, ip: string): Promise<boolean> { const verdict = await this.ephemeral.consumeRateLimit(`auth:${endpoint}:${ip}`, this.config.authRatePerMinute, 60); if (!verdict.allowed) this.metrics.rateLimited.inc({ scope: "auth" }); return verdict.allowed; }

  private trackSocket(ws: WebSocket, socket: Socket): void {
    this.sockets.set(ws, socket);
    ws.on("error", () => undefined);
    ws.once("close", () => { this.sockets.delete(ws); this.shutdownDrain?.(); });
  }
  private trackTcpSocket(socket: Socket): void {
    socket.setNoDelay(true);
    this.tcpSockets.add(socket);
    socket.once("close", () => { this.tcpSockets.delete(socket); this.shutdownDrain?.(); });
  }
  private async closeHttpWithDeadline(): Promise<void> {
    const servers = [this.http, this.sidecar].filter((server): server is Server => server?.listening === true);
    if (servers.length === 0) {
      for (const socket of this.sockets.keys()) { try { socket.terminate(); } catch {} }
      for (const socket of this.upgradingSockets) { try { socket.destroy(); } catch {} }
      for (const socket of this.tcpSockets) { try { socket.destroy(); } catch {} }
      return;
    }
    await new Promise<void>((resolve) => {
      let finished = false;
      let deadline: NodeJS.Timeout | undefined;
      let remaining = servers.length;
      const drain = () => { if (remaining === 0 && this.sockets.size === 0 && this.tcpSockets.size === 0 && this.upgradingSockets.size === 0) finish(); };
      const finish = () => {
        if (!finished) {
          finished = true;
          if (deadline !== undefined) clearTimeout(deadline);
          if (this.shutdownDrain === drain) this.shutdownDrain = undefined;
          resolve();
        }
      };
      this.shutdownDrain = drain;
      deadline = setTimeout(() => {
        for (const socket of this.sockets.keys()) { try { socket.terminate(); } catch { /* already gone */ } }
        for (const socket of this.upgradingSockets) { try { socket.destroy(); } catch { /* already gone */ } }
        for (const socket of this.tcpSockets) { try { socket.destroy(); } catch { /* already gone */ } }
        finish();
      }, this.shutdownGraceMs).unref();
      for (const server of servers) server.close(() => { remaining--; drain(); });
    });
  }

  private setupFirstFrame(ws: WebSocket, request: IncomingMessage, endpoint: Endpoint, onAuth: (data: Data, ip: string, install: (handler: (message: Data, binary: boolean) => void) => void) => Promise<void>): void {
    this.metrics.connections.inc({ endpoint, phase: "unauthenticated" });
    const timeout = setTimeout(() => this.closeSocket(ws, 1008, "authentication timeout"), this.config.authTimeoutMs).unref();
    const finish = () => { clearTimeout(timeout); this.metrics.connections.dec({ endpoint, phase: "unauthenticated" }); };
    ws.once("close", finish);
    ws.once("message", (data, binary) => {
      ws.off("close", finish);
      finish();
      if (binary || bytesOf(data) > MAX_RELAY_CONTROL_FRAME_BYTES) { this.metrics.authFailures.inc({ endpoint, reason: "bad_frame" }); this.sendErrorAndClose(ws, "bad_frame", "invalid control frame"); return; }

      // Only one host device-sync may be pipelined during authentication.
      // The client and stream never have a pre-ready data frame.
      let queued: Data | undefined;
      const pending = (message: Data, isBinary: boolean) => {
        if (endpoint !== "host" || isBinary || bytesOf(message) > MAX_RELAY_CONTROL_FRAME_BYTES || queued !== undefined) { this.closeSocket(ws, 1008, "pre-ready frame invalid"); return; }
        try {
          if (parseRelayHostControlMessage(safeJson(message)).type !== "host.device-sync") throw new Error("not a device sync");
        } catch { this.closeSocket(ws, 1008, "pre-ready frame invalid"); return; }
        queued = message;
      };
      ws.on("message", pending);
      const install = (handler: (message: Data, binary: boolean) => void) => {
        // Let the upgrade request and auth closures go as soon as we switch handlers.
        ws.off("message", pending).on("message", handler);
        if (queued !== undefined) handler(queued, false);
      };
      const ip = this.peerIp(request);
      void onAuth(data, ip, install).catch((error) => { this.logger.warn({ event: "relay.auth_error", endpoint, ip, error: errorKind(error) }, "authentication failed"); this.metrics.authFailures.inc({ endpoint, reason: "internal" }); this.sendErrorAndClose(ws, "internal", "relay unavailable"); });
    });
  }

  private handleHost(ws: WebSocket, request: IncomingMessage): void {
    this.setupFirstFrame(ws, request, "host", async (data, ip, install) => {
      let auth;
      try { auth = parseRelayHostAuthentication(safeJson(data)); } catch { this.sendErrorAndClose(ws, "bad_frame", "expected host authentication"); return; }
      const [allowed, depsOk] = await Promise.all([
        this.allowAuth("host", ip),
        this.checkDependencies(),
      ]);
      if (!allowed) { this.sendErrorAndClose(ws, "rate_limited", "too many attempts", 60_000); return; }
      if (!isOpen(ws) || this.stopping) return;
      if (!depsOk) { this.failAllRoutes("dependency health check failed"); this.sendErrorAndClose(ws, "internal", "relay unavailable"); return; }
      if (!isOpen(ws) || this.stopping) return;
      if (!routeIdMatchesHostSecret(auth.routeId, auth.hostSecret)) { this.metrics.authFailures.inc({ endpoint: "host", reason: "unauthorized" }); this.sendErrorAndClose(ws, "unauthorized", "authentication failed"); return; }
      const route = await this.routes.ensureRoute(auth.routeId);
      if (route === null) { this.sendErrorAndClose(ws, "route_unavailable", "route disabled"); return; }
      if (!isOpen(ws) || this.stopping) return;
      let host!: HostConnection;
      const readyTimeout = setTimeout(() => this.failHost(host, "initial snapshot timeout"), this.config.authTimeoutMs).unref();
      const quic = request.headers["x-prospero-quic"] === "1";
      host = { id: randomUUID(), routeId: auth.routeId, quic, ws, generation: null, online: false, readySent: false, syncing: false, closed: false, lastHeartbeat: Date.now(), readyTimeout, controlChain: Promise.resolve(), authenticatedMetric: true };
      const prior = this.hosts.get(host.routeId);
      this.hosts.set(host.routeId, host);
      if (prior !== undefined && prior.id !== host.id) {
        this.failHost(prior, "host superseded", 4009);
        this.closeSocket(prior.ws, 4009, "superseded by newer host");
      }
      this.metrics.connections.inc({ endpoint: "host", phase: "authenticated" });
      install((message, binary) => this.enqueueHostControl(host, message, binary));
      ws.once("close", () => this.hostClosed(host));
      this.logger.info({ event: "relay.host_authenticated", route: opaqueLogId(host.routeId) }, "host authenticated; awaiting device snapshot");
    });
  }

  private enqueueHostControl(host: HostConnection, data: Data, binary: boolean): void {
    host.controlChain = host.controlChain
      .then(async () => { if (!host.closed) await this.handleHostControl(host, data, binary); })
      .catch((error: unknown) => this.handleHostControlFailure(host, error));
  }

  private handleHostControlFailure(host: HostConnection, error: unknown): void {
    if (!this.isCurrentHost(host)) {
      // SnapshotGenerationError is raised by RouteStore only after rollback,
      // so a superseded host's rejected snapshot has no side effect to fence.
      if (error instanceof SnapshotGenerationError) return;
      // A generic rejection may have happened after a snapshot/cache/presence
      // write committed. Its old identity cannot be proven harmless, so fail
      // the current route owner and every stream it owns closed as well.
      this.logger.warn({ event: "relay.stale_host_control_failed", route: opaqueLogId(host.routeId), error: errorKind(error) }, "stale host control failed ambiguously; route failed closed");
      const current = this.hosts.get(host.routeId);
      if (current !== undefined && current.id !== host.id) this.failHost(current, "ambiguous stale host control failure");
      // There might be no newer owner, or the stale write might have replaced
      // that owner's presence immediately before its failure. Compare-delete
      // the stale identity in either case.
      this.clearHostPresence(host, "ambiguous stale host control failure");
      return;
    }
    if (error instanceof SnapshotGenerationError) this.sendErrorAndClose(host.ws, "bad_frame", "stale or inconsistent device snapshot");
    else this.sendErrorAndClose(host.ws, "internal", "relay unavailable");
    this.logger.warn({ event: "relay.host_control_failed", route: opaqueLogId(host.routeId), error: errorKind(error) }, "host control failed closed");
    this.failHost(host, "host control failure");
  }

  private async handleHostControl(host: HostConnection, data: Data, binary: boolean): Promise<void> {
    if (!this.isCurrentHost(host)) return;
    if (binary || bytesOf(data) > MAX_RELAY_CONTROL_FRAME_BYTES) { this.failHost(host, "invalid control frame", 1008); return; }
    let control;
    try { control = parseRelayHostControlMessage(safeJson(data)); } catch { this.failHost(host, "invalid control frame", 1008); return; }
    if (control.type === "host.device-sync") {
      // A full replacement is never advertised as online while its DB/cache/event
      // work is incomplete. Existing data sockets remain opaque until a failure
      // closes them, but no new offer can be created in this interval.
      host.online = false; host.syncing = true;
      const credentials: SnapshotCredential[] = control.credentials.map((item) => item.revoked === true ? { deviceId: item.deviceId, revoked: true } : { deviceId: item.deviceId, credentialDigest: item.credentialDigest });
      const snapshot = await this.routes.applyDeviceSnapshot(host.routeId, control.generation, credentials);
      if (!this.fenceHost(host)) return;
      if (snapshot === null) { this.sendErrorAndClose(host.ws, "route_unavailable", "route disabled"); this.failHost(host, "route disabled", 1008); return; }
      host.cacheSnapshot = { devices: snapshot.devices, disabledAt: snapshot.route.disabledAt };
      for (const device of snapshot.devices) {
        if (!this.fenceHost(host)) return;
        await this.ephemeral.cacheCredential(device, snapshot.route.disabledAt, this.config.credentialCacheTtlSeconds);
        if (!this.fenceHost(host)) { void this.repairCurrentHostCache(host.routeId); return; }
      }
      for (const device of snapshot.devices) {
        if (device.revokedAt !== null) {
          if (!this.fenceHost(host)) return;
          await this.ephemeral.publish({ type: "device.revoked", routeId: host.routeId, deviceId: device.deviceId });
          if (!this.fenceHost(host)) return;
        }
      }
      if (!this.fenceHost(host)) return;
      await this.ephemeral.setPresence(host.routeId, host.id, this.config.presenceTtlSeconds);
      if (!this.fenceHost(host)) return;
      host.generation = control.generation;
      host.lastHeartbeat = Date.now();
      host.online = true; host.syncing = false;
      await this.reassertPresenceIfNeeded(host);
      if (!this.fenceHost(host)) return;
      this.sendControl(host.ws, { type: "host.device-sync.ack", v: RELAY_PROTOCOL_VERSION, generation: control.generation }, () => this.failHost(host, "host sync acknowledgement write failed"));
      if (!host.readySent) {
        host.readySent = true; clearTimeout(host.readyTimeout);
        host.heartbeatWatch = setInterval(() => { if (Date.now() - host.lastHeartbeat > this.config.presenceTtlSeconds * 1000) this.failHost(host, "host heartbeat timeout"); }, Math.max(1_000, Math.floor(this.config.presenceTtlSeconds * 500))).unref();
        this.sendControl(host.ws, { type: "host.ready", v: RELAY_PROTOCOL_VERSION, routeId: host.routeId, generation: control.generation }, () => this.failHost(host, "host ready write failed"));
        this.logger.info({ event: "relay.host_online", route: opaqueLogId(host.routeId) }, "host snapshot synchronized");
      }
      return;
    }
    if (control.type === "host.heartbeat") {
      if (!host.online || host.generation !== control.generation) { this.sendErrorAndClose(host.ws, "stream_not_ready", "host snapshot is not current"); this.failHost(host, "host snapshot is not current", 1008); return; }
      if (!(await this.ready())) { if (this.isCurrentHost(host)) throw new Error("relay dependency unavailable during heartbeat"); return; }
      if (!this.fenceHost(host)) return;
      await this.ephemeral.setPresence(host.routeId, host.id, this.config.presenceTtlSeconds);
      if (!this.fenceHost(host)) return;
      host.lastHeartbeat = Date.now();
      this.sendControl(host.ws, { type: "host.heartbeat.ack", v: RELAY_PROTOCOL_VERSION, generation: control.generation }, () => this.failHost(host, "host heartbeat acknowledgement write failed"));
      return;
    }
    if ((control.type === "stream.revoke" || control.type === "stream.close") && this.streams.has(control.streamId)) { const stream = this.streams.get(control.streamId)!; if (stream.hostConnectionId === host.id) this.closeStream(stream, 1000, control.code); return; }
    this.failHost(host, "unexpected control frame", 1008);
  }

  private hostClosed(host: HostConnection): void {
    if (host.authenticatedMetric) { this.metrics.connections.dec({ endpoint: "host", phase: "authenticated" }); host.authenticatedMetric = false; }
    host.closed = true; host.online = false; host.syncing = false; clearTimeout(host.readyTimeout);
    if (host.heartbeatWatch !== undefined) clearInterval(host.heartbeatWatch);
    if (this.hosts.get(host.routeId)?.id === host.id) {
      this.hosts.delete(host.routeId);
      this.pendingPresenceRepairs.delete(host.routeId);
    }
    this.clearHostPresence(host, "host close");
    for (const stream of this.streams.values()) if (stream.hostConnectionId === host.id) this.closeStream(stream, 1013, "host disconnected");
  }

  private failHost(host: HostConnection, reason: string, code = 1013): void {
    if (host.closed) return;
    host.closed = true; host.online = false; host.syncing = false; clearTimeout(host.readyTimeout);
    if (host.heartbeatWatch !== undefined) clearInterval(host.heartbeatWatch);
    if (this.hosts.get(host.routeId)?.id === host.id) {
      this.hosts.delete(host.routeId);
      this.pendingPresenceRepairs.delete(host.routeId);
    }
    for (const stream of [...this.streams.values()]) if (stream.hostConnectionId === host.id) this.closeStream(stream, code, reason);
    this.clearHostPresence(host, "host failure");
    this.closeSocket(host.ws, code, reason);
  }

  /** A host promise may act only while it is still the route's live identity. */
  private isCurrentHost(host: HostConnection): boolean {
    return !this.stopping && !host.closed && isOpen(host.ws) && this.hosts.get(host.routeId)?.id === host.id;
  }
  private fenceHost(host: HostConnection): boolean {
    if (this.isCurrentHost(host)) return true;
    // A stale setPresence may have completed immediately before this check.
    // Remove only that identity, then reassert the current owner because the
    // old write could have temporarily overwritten it before compare-delete.
    void this.repairPresenceAfterStaleHost(host);
    return false;
  }
  private clearHostPresence(host: HostConnection, context: string): void {
    void this.ephemeral.clearPresence(host.routeId, host.id).catch((error: unknown) => this.logger.warn({ event: "relay.presence_clear_failed", route: opaqueLogId(host.routeId), error: errorKind(error), context }, "presence clear failed"));
  }
  private async repairPresenceAfterStaleHost(stale: HostConnection): Promise<void> {
    try {
      await this.ephemeral.clearPresence(stale.routeId, stale.id);
      await this.restoreNewestPresence(stale.routeId);
    } catch (error) {
      const current = this.hosts.get(stale.routeId);
      this.logger.warn({ event: "relay.presence_repair_failed", route: opaqueLogId(stale.routeId), error: errorKind(error) }, "stale presence repair failed closed");
      if (current !== undefined && this.isCurrentHost(current)) this.failHost(current, "stale presence repair failed");
    }
  }
  private async reassertPresenceIfNeeded(host: HostConnection): Promise<void> {
    if (!this.pendingPresenceRepairs.delete(host.routeId)) return;
    if (!this.fenceHost(host)) return;
    await this.restoreNewestPresence(host.routeId);
  }
  /**
   * setPresence has no owner compare-and-set primitive. If a superseded host
   * completes a write after a newer host, clear only the stale identity and
   * resolve the owner again. Repeated churn is bounded and fails the surviving
   * route closed rather than leaving it falsely advertised or silently offline.
   */
  private async restoreNewestPresence(routeId: string): Promise<void> {
    for (let attempt = 0; attempt < MAX_PRESENCE_REPAIR_ATTEMPTS; attempt += 1) {
      const current = this.hosts.get(routeId);
      if (current === undefined || !this.isCurrentHost(current)) return;
      if (!current.online) { this.pendingPresenceRepairs.add(routeId); return; }
      await this.ephemeral.setPresence(current.routeId, current.id, this.config.presenceTtlSeconds);
      if (this.isCurrentHost(current)) return;
      // The identity changed during the await. This compare-and-delete cannot
      // erase the newer owner; loop to re-resolve and reassert that owner.
      await this.ephemeral.clearPresence(current.routeId, current.id);
    }
    const current = this.hosts.get(routeId);
    if (current !== undefined && this.isCurrentHost(current)) this.failHost(current, "presence ownership did not stabilize");
  }
  private async repairCurrentHostCache(routeId: string): Promise<void> {
    const current = this.hosts.get(routeId);
    if (current === undefined || !this.isCurrentHost(current) || current.cacheSnapshot === undefined) return;
    try {
      for (const device of current.cacheSnapshot.devices) {
        if (!this.isCurrentHost(current)) return;
        await this.ephemeral.cacheCredential(device, current.cacheSnapshot.disabledAt, this.config.credentialCacheTtlSeconds);
        if (!this.isCurrentHost(current)) return;
      }
    } catch (error) {
      if (this.isCurrentHost(current)) this.handleHostControlFailure(current, error);
    }
  }

  private handleClient(ws: WebSocket, request: IncomingMessage): void {
    const quic = this.quicPeers.has(request);
    const early = !quic && request.headers["x-prospero-greeting"] === "1";
    this.setupFirstFrame(ws, request, "client", async (data, ip, install) => {
      let control;
      try { control = parseRelayClientControlMessage(safeJson(data)); } catch { this.sendErrorAndClose(ws, "bad_frame", "expected client.open"); return; }
      if (control.type !== "client.open") { this.sendErrorAndClose(ws, "bad_frame", "expected client.open"); return; }
      let leaseId: string | undefined;
      try {
        const [allowed, depsOk] = await Promise.all([
          this.allowAuth("client", ip),
          this.checkDependencies(),
        ]);
        if (!allowed) { this.sendErrorAndClose(ws, "rate_limited", "too many attempts", 60_000); return; }
        if (!isOpen(ws) || this.stopping) return;
        if (!depsOk) {
          this.failAllRoutes("dependency health check failed");
          this.failRoute(control.routeId, "dependency health check failed");
          this.sendErrorAndClose(ws, "internal", "relay unavailable");
          return;
        }
        if (!isOpen(ws) || this.stopping) return;
        const authenticated = await this.authenticateClient(control.routeId, control.deviceId, control.token);
        if (authenticated === null) { this.metrics.authFailures.inc({ endpoint: "client", reason: "unauthorized" }); this.sendErrorAndClose(ws, "unauthorized", "authentication failed"); return; }
        if (!isOpen(ws) || this.stopping) return;
        const host = this.hosts.get(control.routeId);
        if (host === undefined || !host.online || host.syncing || !this.isCurrentHost(host)) { this.sendErrorAndClose(ws, "route_unavailable", "route is offline"); return; }
        if (quic && !host.quic) { this.sendErrorAndClose(ws, "route_unavailable", "use WebSocket"); return; }
        leaseId = randomOpaque(24);
        if (!(await this.ephemeral.acquireStreamLease(control.routeId, leaseId, this.config.maxStreamsPerRoute, STREAM_LEASE_TTL_MS))) { this.sendErrorAndClose(ws, "rate_limited", "stream limit reached", 1_000); return; }
        if (!isOpen(ws) || this.stopping || !this.isCurrentHost(host)) { await this.releaseLeaseAfterFailedOpen(control.routeId, leaseId); leaseId = undefined; return; }
        const streamId = randomOpaque(24); const ticketValue = randomOpaque(32); const expiresAt = Date.now() + this.config.ticketTimeoutMs;
        const ticket: StreamTicket = { streamId, ticket: ticketValue, routeId: control.routeId, hostConnectionId: host.id, clientDeviceId: authenticated.device.deviceId, expiresAt };
        await this.ephemeral.createTicket(ticket);
        // The client or the host may have disappeared while durable ticket
        // creation was awaiting Redis. Do not leave either a lease or a pending
        // stream owned by an already-closed socket.
        if (!isOpen(ws) || this.stopping || !this.isCurrentHost(host)) {
          await this.ephemeral.invalidateTicket(ticketValue);
          await this.releaseLeaseAfterFailedOpen(control.routeId, leaseId);
          leaseId = undefined;
          return;
        }
        const timeout = setTimeout(() => { const stream = this.streams.get(streamId); if (stream !== undefined && !stream.ready) this.closeStream(stream, 1013, "host stream timeout"); }, this.config.ticketTimeoutMs).unref();
        const leaseWatch = setInterval(() => this.refreshStreamLease(streamId), Math.floor(STREAM_LEASE_TTL_MS / 2)).unref();
        const stream: StreamConnection = { id: streamId, routeId: control.routeId, quic, clientDeviceId: authenticated.device.deviceId, hostConnectionId: host.id, client: ws, ready: false, timeout, ticket: ticketValue, leaseId, leaseWatch, closed: false, clientMetric: true, hostMetric: false };
        this.streams.set(streamId, stream); this.metrics.streams.inc(); this.metrics.connections.inc({ endpoint: "client", phase: "authenticated" });
        install((message, binary) => this.fromClient(stream, message, binary));
        ws.once("error", (error) => this.closeStream(stream, closeCodeForSocketError(error), "client socket error", false));
        ws.once("close", (code) => {
          if (stream.clientMetric) { this.metrics.connections.dec({ endpoint: "client", phase: "authenticated" }); stream.clientMetric = false; }
          this.closeStream(stream, code === 1009 ? 1009 : 1000, "client disconnected", false);
        });
        this.sendControl(
          ws,
          { type: "client.status", v: RELAY_PROTOCOL_VERSION, status: "pending", streamId, expiresAt, ...(early && { earlyGreeting: true }) },
          () => this.closeStream(stream, 1013, "client pending write failed", false),
          () => {
            // Do not offer a stream that a synchronously closing client has
            // already cancelled. The status write is the ordering boundary.
            if (stream.closed || !isOpen(ws) || !this.isCurrentHost(host)) { this.closeStream(stream, 1000, "client disappeared before offer", false); return; }
            if (early) stream.greeting = true;
            this.sendControl(host.ws, { type: "stream.offer", v: RELAY_PROTOCOL_VERSION, streamId, ticket: ticketValue, deviceId: authenticated.device.deviceId, expiresAt, ...(quic && { quic: true }) }, () => this.failHost(host, "stream offer write failed"));
          },
        );
        leaseId = undefined; // Stream ownership takes over exact release below.
      } catch (error) {
        if (leaseId !== undefined) await this.releaseLeaseAfterFailedOpen(control.routeId, leaseId);
        this.logger.warn({ event: "relay.client_open_failed", route: opaqueLogId(control.routeId), error: errorKind(error) }, "client open failed closed");
        this.failRoute(control.routeId, "client open dependency failure");
        this.sendErrorAndClose(ws, "internal", "relay unavailable");
      }
    });
  }

  private failRoute(routeId: string, reason: string): void { const host = this.hosts.get(routeId); if (host !== undefined) this.failHost(host, reason); }
  private failAllRoutes(reason: string): void { for (const host of [...this.hosts.values()]) this.failHost(host, reason); }
  private async releaseLeaseAfterFailedOpen(routeId: string, leaseId: string): Promise<void> {
    try { await this.ephemeral.releaseStreamLease(routeId, leaseId); }
    catch (error) { this.logger.warn({ event: "relay.lease_release_failed", route: opaqueLogId(routeId), error: errorKind(error) }, "lease release failed closed"); this.failRoute(routeId, "stream lease release failed"); }
  }
  private refreshStreamLease(streamId: string): void {
    const stream = this.streams.get(streamId);
    if (stream === undefined || stream.closed) return;
    void this.ephemeral.renewStreamLease(stream.routeId, stream.leaseId, STREAM_LEASE_TTL_MS)
      .then((renewed) => { if (!renewed) this.failRoute(stream.routeId, "stream lease lost"); })
      .catch((error: unknown) => { this.logger.warn({ event: "relay.lease_renew_failed", route: opaqueLogId(stream.routeId), error: errorKind(error) }, "lease renewal failed closed"); this.failRoute(stream.routeId, "stream lease renewal failed"); });
  }

  private async authenticateClient(routeId: string, deviceId: string, token: string): Promise<AuthenticatedDevice | null> {
    const cached = await this.ephemeral.getCachedCredential(routeId, deviceId);
    if (cached !== null) {
      if (cached.disabledAt !== null || cached.device.revokedAt !== null || !equalCredentialDigest(cached.device.credentialDigest, token)) {
        return null;
      }
      return {
        route: {
          routeId,
          generation: this.hosts.get(routeId)?.generation ?? 0,
          disabledAt: null,
          createdAt: cached.device.createdAt,
          lastSeenAt: cached.device.lastSeenAt,
        },
        device: cached.device,
      };
    }
    const authenticated = await this.routes.authenticate(routeId, deviceId, token);
    if (authenticated !== null) await this.ephemeral.cacheCredential(authenticated.device, authenticated.route.disabledAt, this.config.credentialCacheTtlSeconds);
    return authenticated;
  }

  private handleStream(ws: WebSocket, request: IncomingMessage): void {
    this.setupFirstFrame(ws, request, "stream", async (data, ip, install) => {
      let control;
      try { control = parseRelayStreamControlMessage(safeJson(data)); } catch { this.sendErrorAndClose(ws, "bad_frame", "expected stream.accept"); return; }
      if (control.type !== "stream.accept") { this.sendErrorAndClose(ws, "bad_frame", "expected stream.accept"); return; }
      const expected = this.streams.get(control.streamId);
      try {
        const [allowed, depsOk] = await Promise.all([
          this.allowAuth("stream", ip),
          this.checkDependencies(),
        ]);
        if (!allowed) { this.sendErrorAndClose(ws, "rate_limited", "too many attempts", 60_000); return; }
        if (!isOpen(ws)) { if (expected !== undefined) this.closeStream(expected, 1008, "pre-ready stream frame"); return; }
        if (!depsOk) {
          this.failAllRoutes("dependency health check failed");
          if (expected !== undefined) this.failRoute(expected.routeId, "dependency health check failed");
          this.sendErrorAndClose(ws, "internal", "relay unavailable");
          return;
        }
        if (!isOpen(ws)) { if (expected !== undefined) this.closeStream(expected, 1008, "pre-ready stream frame"); return; }
        if (expected !== undefined && expected.quic !== this.quicPeers.has(request)) {
          this.sendErrorAndClose(ws, "ticket_invalid", "stream ticket invalid");
          return;
        }
        const redemption = await this.ephemeral.redeemTicket(control.ticket, control.streamId);
        if (redemption.status !== "ok") {
          const code: RelayErrorCode = redemption.status === "used" ? "ticket_used" : redemption.status === "expired" ? "ticket_expired" : "ticket_invalid";
          this.metrics.authFailures.inc({ endpoint: "stream", reason: code });
          this.sendErrorAndClose(ws, code, code === "ticket_used" ? "stream ticket already used" : code === "ticket_expired" ? "stream ticket expired" : "stream ticket invalid");
          return;
        }
        const ticket = redemption.ticket;
        const stream = this.streams.get(ticket.streamId); const host = this.hosts.get(ticket.routeId);
        if (stream === undefined || stream.closed || host === undefined || !host.online || host.syncing || !this.isCurrentHost(host) || host.id !== ticket.hostConnectionId || host.id !== stream.hostConnectionId) {
          if (stream !== undefined) this.closeStream(stream, 1013, "ticket no longer routable");
          this.sendErrorAndClose(ws, "ticket_invalid", "stream ticket invalid");
          return;
        }
        if (!isOpen(ws) || !isOpen(stream.client) || stream.closed) { this.closeStream(stream, 1013, "stream peer disconnected"); return; }
        stream.host = ws; clearTimeout(stream.timeout); this.metrics.connections.inc({ endpoint: "stream", phase: "authenticated" }); stream.hostMetric = true;
        ws.once("error", (error) => this.closeStream(stream, closeCodeForSocketError(error), "host stream socket error"));
        ws.once("close", (code) => {
          if (stream.hostMetric) { this.metrics.connections.dec({ endpoint: "stream", phase: "authenticated" }); stream.hostMetric = false; }
          this.closeStream(stream, code === 1009 ? 1009 : 1000, "host stream disconnected");
        });
        // Both sockets transition only after ready is emitted; after this no frame is parsed by the relay.
        const hostReady = this.sendControl(ws, { type: "stream.ready", v: RELAY_PROTOCOL_VERSION, streamId: stream.id }, () => this.closeStream(stream, 1013, "host stream ready write failed"));
        const clientReady = this.sendControl(stream.client, { type: "stream.ready", v: RELAY_PROTOCOL_VERSION, streamId: stream.id }, () => this.closeStream(stream, 1013, "client stream ready write failed"));
        if (!hostReady || !clientReady || stream.closed || !isOpen(ws) || !isOpen(stream.client)) { this.closeStream(stream, 1013, "stream ready peer unavailable"); return; }
        stream.ready = true;
        install((message, binary) => this.fromHost(stream, message, binary));
        const greeting = stream.greeting;
        delete stream.greeting;
        if (greeting !== undefined && greeting !== true) this.fromClient(stream, greeting, false);
      } catch (error) {
        if (expected !== undefined) this.failRoute(expected.routeId, "stream accept dependency failure");
        this.logger.warn({ event: "relay.stream_accept_failed", stream: opaqueLogId(control.streamId), error: errorKind(error) }, "stream accept failed closed");
        this.sendErrorAndClose(ws, "internal", "relay unavailable");
      }
    });
  }

  private fromClient(stream: StreamConnection, data: Data, binary: boolean): void {
    if (!stream.ready) {
      // Only after admission and client.status. The phone can overlap its
      // public greeting with the host's dial. Never forward before redemption.
      if (stream.greeting === true && !binary && bytesOf(data) <= 256) { stream.greeting = data; return; }
      this.closeStream(stream, 1008, "stream not ready");
      return;
    }
    this.forward(stream, stream.host, data, binary, "client_to_host");
  }

  private fromHost(stream: StreamConnection, data: Data, binary: boolean): void {
    if (!stream.ready) { this.closeStream(stream, 1008, "stream not ready"); return; }
    this.forward(stream, stream.client, data, binary, "host_to_client");
  }

  private forward(stream: StreamConnection, target: WebSocket | undefined, data: Data, binary: boolean, direction: "client_to_host" | "host_to_client"): void {
    if (stream.closed) return;
    const source = direction === "client_to_host" ? stream.client : stream.host;
    if (!isOpen(target) || source === undefined) { this.closeStream(stream, 1013, "peer unavailable"); return; }
    const size = bytesOf(data);
    if (size > MAX_RELAY_DATA_FRAME_BYTES) { this.closeStream(stream, 1009, "frame too large"); return; }
    const queued = target.bufferedAmount + size;
    if (queued > BACKPRESSURE_LIMIT_BYTES) { this.closeStream(stream, 1013, "backpressure limit"); return; }
    // Stop reading only from the producer. A phone catching up on output
    // can still send input through the other half of the same connection.
    if (queued >= PAUSE_BYTES && !source.isPaused) {
      source.pause();
      this.paused.set(source, setTimeout(() => this.closeStream(stream, 1013, "peer stalled"), STALLED_MS).unref());
    }
    // No decode, JSON parse, decryption, recompression, or framing conversion occurs here.
    try {
      target.send(data, { binary, compress: false }, (error) => {
        if (error != null) this.closeStream(stream, 1013, "write failed");
        else if (source.isPaused && target.bufferedAmount <= RESUME_BYTES) this.resumeSource(source);
      });
      // Send the first frame immediately. Group any following frames in
      // the same read into a TCP writev without waiting on a timer.
      const wire = this.sockets.get(target);
      if (wire !== undefined && wire.writableCorked === 0 && size <= 8192) {
        wire.cork();
        process.nextTick(() => wire.uncork());
      }
    }
    catch { this.closeStream(stream, 1013, "write failed"); return; }
    this.metrics.forwardedFrames.inc({ direction, kind: binary ? "binary" : "text" });
    this.metrics.forwardedBytes.inc({ direction }, size);
  }

  private resumeSource(source: WebSocket): void {
    clearTimeout(this.paused.get(source));
    this.paused.delete(source);
    source.resume();
  }

  private closeStream(stream: StreamConnection, code: number, reason: string, closeClient = true): void {
    if (stream.closed) return;
    stream.closed = true; clearTimeout(stream.timeout); clearInterval(stream.leaseWatch); this.streams.delete(stream.id); this.metrics.streams.dec();
    // Closing also needs to read the peer's close frame.
    if (stream.client.isPaused) this.resumeSource(stream.client);
    if (stream.host?.isPaused) this.resumeSource(stream.host);
    void this.ephemeral.releaseStreamLease(stream.routeId, stream.leaseId).catch((error: unknown) => {
      this.logger.warn({ event: "relay.lease_release_failed", route: opaqueLogId(stream.routeId), error: errorKind(error) }, "lease release failed closed");
      this.failRoute(stream.routeId, "stream lease release failed");
    });
    if (!stream.ready) {
      // Let the ticket's exact Redis expiry produce ticket_expired after an offer
      // times out. Explicit cancellation/destruction remains ticket_invalid.
      if (reason !== "host stream timeout") void this.ephemeral.invalidateTicket(stream.ticket).catch((error: unknown) => {
        this.logger.warn({ event: "relay.ticket_invalidate_failed", route: opaqueLogId(stream.routeId), error: errorKind(error) }, "ticket invalidation failed closed");
        this.failRoute(stream.routeId, "ticket invalidation failed");
      });
      const close = { type: "stream.close", v: RELAY_PROTOCOL_VERSION, streamId: stream.id, code: code === 1013 ? "expired" : "peer_closed" };
      if (closeClient && isOpen(stream.client)) this.sendControl(stream.client, close, () => this.closeSocket(stream.client, code, reason));
      if (isOpen(stream.host)) this.sendControl(stream.host, close, () => this.closeSocket(stream.host, code, reason));
      const host = this.hosts.get(stream.routeId);
      if (host !== undefined && host.id === stream.hostConnectionId && this.isCurrentHost(host)) this.sendControl(host.ws, { type: "stream.revoke", v: RELAY_PROTOCOL_VERSION, streamId: stream.id, code: code === 1013 ? "expired" : "normal" }, () => this.failHost(host, "stream revoke write failed"));
    }
    if (closeClient) this.closeSocket(stream.client, code, reason);
    this.closeSocket(stream.host, code, reason);
  }

  private sendErrorAndClose(ws: WebSocket, code: RelayErrorCode, message: string, retryAfterMs?: number): void {
    if (isOpen(ws)) {
      // ws serializes the close frame after already queued data, so send the stable
      // control error first and initiate close immediately rather than relying on a
      // write callback (which is not guaranteed after a peer begins closing).
      this.sendControl(ws, { type: "error", v: RELAY_PROTOCOL_VERSION, code, message, ...(retryAfterMs === undefined ? {} : { retryAfterMs }) });
      this.closeSocket(ws, 1008, message);
    } else this.closeSocket(ws, 1008, message);
  }
  private sendControl(ws: WebSocket | undefined, message: unknown, onError?: () => void, onSent?: () => void): boolean {
    if (!isOpen(ws)) { onError?.(); return false; }
    try { ws.send(JSON.stringify(message), { compress: false }, (error) => { if (error != null) onError?.(); else onSent?.(); }); return true; }
    catch { onError?.(); return false; }
  }
  private closeSocket(ws: WebSocket | undefined, code: number, reason: string): void { if (isOpen(ws)) { try { ws.close(code, reason.slice(0, 123)); } catch { try { ws.terminate(); } catch { /* already gone */ } } } }

  private applyEvent(event: RelayEvent): void {
    if (event.type === "route.disabled") { const host = this.hosts.get(event.routeId); if (host !== undefined) this.failHost(host, "route disabled", 1008); for (const stream of this.streams.values()) if (stream.routeId === event.routeId) this.closeStream(stream, 1008, "route disabled"); return; }
    if (event.type === "device.revoked" && event.deviceId !== undefined) for (const stream of this.streams.values()) if (stream.routeId === event.routeId && stream.clientDeviceId === event.deviceId) this.closeStream(stream, 1008, "device revoked");
  }
  private async runCleanup(): Promise<void> {
    try {
      const count = await this.routes.cleanupInactiveRoutes(new Date(Date.now() - OFFLINE_CLEANUP_MS));
      if (count > 0) this.logger.info({ event: "relay.routes_cleaned", count }, "removed inactive routes");
    } catch (error) {
      this.logger.warn({ event: "relay.cleanup_failed", error: errorKind(error) }, "route cleanup failed");
      for (const host of this.hosts.values()) this.failHost(host, "route cleanup dependency failure");
    }
  }
}
