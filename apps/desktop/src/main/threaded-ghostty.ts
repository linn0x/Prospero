import type { BrowserWindow } from "electron";
import type { TerminalStreamState } from "../renderer/src/terminal-stream-controller";
import { NativeSurfaceHost, type GhosttySurfaceUpdate } from "./native-ghostty";
import createWorker from "./native-terminal-worker?nodeWorker";
import { TerminalThread, type SurfaceCommand, type TransportCommand } from "./terminal-thread";

type Connection = { baseUrl: string; token: string };
type Transport = TerminalThread<TransportCommand, SurfaceCommand>;
type Surface = { window: BrowserWindow; contentsId: number; readOnly: boolean; shown?: GhosttySurfaceUpdate };

/** How long a deselected terminal stays up, counted again once its successor is shown: two 60Hz frames. */
const HANDOVER_MS = 34;

export class ThreadedGhosttyManager extends NativeSurfaceHost {
  private transport: Transport | undefined;
  private endpoint: Connection | undefined;
  private ticket = 0;
  private opening = new Map<number, { window: BrowserWindow; contentsId: number }>();
  private surfaces = new Map<number, Surface>();
  private awaitingFocus = new WeakSet<BrowserWindow>();
  private retiring = new Map<number, { timer: ReturnType<typeof setTimeout>; hide: () => void }>();

  constructor(
    appPath: string,
    private connection: () => Connection,
    private onState: (id: number, state: TerminalStreamState) => void,
    private onError: (id: number, message: string) => void,
    shortcut: (id: number, action: "toggle-focus" | "project-search" | "terminal-search") => void,
    focus: (id: number, focused: boolean) => void,
    paste: (id: number) => boolean,
  ) { super(appPath, shortcut, focus, paste); }

  protected ownsSurface(id: number): boolean { return this.surfaces.has(id); }
  protected canInput(id: number): boolean { return this.surfaces.get(id)?.readOnly === false; }

  private start(): Transport {
    const endpoint = this.connection();
    if (this.transport && this.endpoint?.baseUrl === endpoint.baseUrl && this.endpoint.token === endpoint.token) return this.transport;
    if (this.transport) this.closeAll();
    const worker = createWorker({ workerData: { ...endpoint, appPath: this.appPath, bundle: this.bundle() } });
    const transport: Transport = new TerminalThread<TransportCommand, SurfaceCommand>(worker, cmd => this.apply(cmd));
    const failed = () => {
      if (this.transport !== transport) return;
      for (const id of this.surfaces.keys()) {
        this.onState(id, { connected: false, syncing: false, readOnly: true, controller: false, exited: false });
        this.onError(id, "Terminal transport stopped");
      }
      this.closeAll();
    };
    worker.once("error", error => { console.error("Terminal worker failed", error.message); failed(); });
    worker.once("exit", failed);
    worker.unref();
    this.endpoint = endpoint;
    this.transport = transport;
    return transport;
  }

  private apply(cmd: SurfaceCommand): number | void {
    if (cmd.kind === "create") {
      const target = this.opening.get(cmd.ticket);
      if (!target || target.window.isDestroyed() || target.window.webContents.isDestroyed()
        || target.window.webContents.id !== target.contentsId) throw new Error("Native window closed");
      const id = this.loadAddon().create(target.window.getNativeWindowHandle(), cmd.command, cmd.options);
      this.surfaces.set(id, { window: target.window, contentsId: target.contentsId, readOnly: true });
      return id;
    }
    const surface = this.surfaces.get(cmd.id);
    if (!surface) return;
    switch (cmd.kind) {
      case "destroy": return this.destroy(cmd.id);
      case "update": return this.applyBounds(cmd.id, surface, cmd.bounds);
      case "grid": this.loadAddon().setGrid?.(cmd.id, cmd.columns, cmd.rows); return;
      case "readOnly":
        surface.readOnly = cmd.value;
        return this.loadAddon().setReadOnly?.(cmd.id, cmd.value);
      case "state": return this.onState(cmd.id, cmd.state);
      case "error": return this.onError(cmd.id, cmd.message);
    }
  }

  async open(window: BrowserWindow, contentsId: number, sessionId: string, fontSize: number, family?: string): Promise<number> {
    const transport = this.start();
    const ticket = ++this.ticket;
    this.opening.set(ticket, { window, contentsId });
    try {
      const id = await transport.call({ kind: "open", ticket, contentsId, sessionId, fontSize, family });
      if (!id || !this.opening.has(ticket) || !this.ownsSurface(id)) throw new Error("Native terminal closed during open");
      return id;
    } finally { this.opening.delete(ticket); }
  }

  private requireTransport(id: number): Transport {
    if (!this.transport || !this.ownsSurface(id)) throw new Error("Native terminal is no longer open");
    return this.transport;
  }

  async update(id: number, bounds: GhosttySurfaceUpdate): Promise<void> {
    await this.requireTransport(id).call({ kind: "update", id, bounds });
  }

  async action(id: number, action: "acquire" | "takeover" | "release"): Promise<void> {
    await this.requireTransport(id).call({ kind: "action", id, action });
  }

  /**
   * Switching sessions hides one surface and shows another in separate
   * messages, and a surface can take a frame to present after it is unhidden.
   * Keep the old one up across both gaps so no blank frame is composited. Only a deselected terminal reports an
   * empty rectangle; one covered by a dialog must still hide at once.
   */
  private applyBounds(id: number, surface: Surface, bounds: GhosttySurfaceUpdate): void {
    const addon = this.loadAddon();
    const retiring = this.retiring.get(id);
    if (retiring) { clearTimeout(retiring.timer); this.retiring.delete(id); }
    const shown = surface.shown;
    if (bounds.visible) surface.shown = bounds;
    else delete surface.shown;
    if (!bounds.visible && bounds.width === 0 && bounds.height === 0 && shown) {
      // Keys must stop reaching the old terminal immediately.
      this.releasingFocus(id, true, () => addon.update(id, { ...shown, focus: false, preserveGrid: true }));
      const hide = (): void => {
        this.retiring.delete(id);
        if (this.surfaces.has(id)) addon.update(id, bounds);
      };
      this.retiring.set(id, { timer: setTimeout(hide, HANDOVER_MS), hide });
      return;
    }
    this.releasingFocus(id, bounds.focus === false || !bounds.visible, () => addon.update(id, bounds));
    if (bounds.visible && !shown) for (const entry of this.retiring.values()) {
      clearTimeout(entry.timer);
      entry.timer = setTimeout(entry.hide, HANDOVER_MS);
    }
  }

  /**
   * A surface that gives up focus leaves the NSWindow itself as first
   * responder, so keys typed into the dialog that just opened go nowhere.
   * Hand the keyboard to the page instead. In the background that waits for
   * the window: focusing the page there could pull Prospero to the front.
   */
  private releasingFocus(id: number, releases: boolean, run: () => void): void {
    const window = this.surfaces.get(id)?.window;
    const focused = releases && this.addon?.inspect?.(id).isFirstResponder;
    run();
    if (!focused || !window || window.isDestroyed()) return;
    const focusPage = (): void => {
      this.awaitingFocus.delete(window);
      if (window.isDestroyed() || window.webContents.isDestroyed()) return;
      if ([...this.surfaces.keys()].some(other => this.addon?.inspect?.(other).isFirstResponder)) return;
      window.webContents.focus();
    };
    if (window.isFocused()) focusPage();
    else if (!this.awaitingFocus.has(window)) { this.awaitingFocus.add(window); window.once("focus", focusPage); }
  }

  private destroy(id: number): void {
    const retiring = this.retiring.get(id);
    if (retiring) { clearTimeout(retiring.timer); this.retiring.delete(id); }
    if (this.surfaces.has(id)) this.releasingFocus(id, true, () => { this.surfaces.delete(id); this.addon?.destroy(id); });
  }

  close(id: number): void {
    if (this.ownsSurface(id)) this.transport?.send({ kind: "close", id });
    this.destroy(id);
  }

  closeAllForContents(contentsId: number): void {
    this.transport?.send({ kind: "detach", contentsId });
    for (const [ticket, target] of this.opening) if (target.contentsId === contentsId) this.opening.delete(ticket);
    for (const [id, surface] of this.surfaces) if (surface.contentsId === contentsId) this.destroy(id);
  }

  closeAll(): void {
    this.transport?.send({ kind: "stop" });
    this.transport?.dispose();
    this.transport = undefined;
    this.endpoint = undefined;
    this.opening.clear();
    for (const id of this.surfaces.keys()) this.destroy(id);
  }
}
