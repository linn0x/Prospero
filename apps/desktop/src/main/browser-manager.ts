import { randomUUID } from "node:crypto";
import { session, WebContentsView, type BrowserWindow } from "electron";
import type {
  BrowserActionRequest,
  BrowserActionResult,
  BrowserAgentActivity,
  BrowserApprovalRequest,
  BrowserBounds,
  BrowserConsoleEntry,
  BrowserHumanTakeover,
  BrowserNetworkEntry,
  BrowserStateSnapshot,
  BrowserTabInfo,
} from "../shared/browser";
import {
  attachCdp,
  captureScreenshot,
  captureSnapshot,
  clickTarget,
  evaluateJs,
  normalizeBrowserUrl,
  pressKey,
  scrollPage,
  selectOption,
  shouldRequireAgentApproval,
  typeTarget,
  urlHost,
  waitForCondition,
} from "./browser-cdp";

const BROWSER_PARTITION = "persist:prospero-browser";
const MAX_TABS = 12;
const MAX_TELEMETRY = 200;
const APPROVAL_TIMEOUT_MS = 60_000;
const HANDOFF_TIMEOUT_MS = 300_000;

type ManagedTab = {
  id: string;
  view: WebContentsView;
  url: string;
  title: string;
  loading: boolean;
  canGoBack: boolean;
  canGoForward: boolean;
  lastError?: string;
  refs: Map<string, number>;
  consoleEntries: BrowserConsoleEntry[];
  networkEntries: BrowserNetworkEntry[];
  pendingRequests: Map<string, { entryId: number; startedAt: number }>;
  cdpHooked: boolean;
};

export class BrowserManager {
  private tabs = new Map<string, ManagedTab>();
  private activeTabId: string | undefined;
  private mountedTabId: string | undefined;
  private bounds: BrowserBounds = { x: 0, y: 0, width: 0, height: 0, visible: false };
  private boundsOwnerId: string | undefined;
  private devMode = false;
  private trustedHosts = new Set<string>();
  private agentActivity: BrowserAgentActivity | undefined;
  private pendingApproval:
    | {
        request: BrowserApprovalRequest;
        resolve: (decision: "allow_once" | "allow_host" | "deny") => void;
        timer: ReturnType<typeof setTimeout>;
      }
    | undefined;
  private humanTakeover:
    | {
        info: BrowserHumanTakeover;
        resolve: (note: string | undefined) => void;
        reject: (error: Error) => void;
        timer: ReturnType<typeof setTimeout>;
      }
    | undefined;
  private nextTelemetryId = 1;
  private telemetryEmitTimer: ReturnType<typeof setTimeout> | undefined;
  private actionQueue: Promise<void> = Promise.resolve();
  private disposed = false;

  constructor(
    private getWindow: () => BrowserWindow | undefined,
    private sendToRenderer: (channel: string, payload: unknown) => void,
  ) {}

  getState(): BrowserStateSnapshot {
    const active = this.activeTab();
    const consoleEntries = active?.consoleEntries ?? [];
    const networkEntries = active?.networkEntries ?? [];
    const devToolsOpen = Boolean(
      active?.view.webContents &&
        !active.view.webContents.isDestroyed() &&
        active.view.webContents.isDevToolsOpened(),
    );
    return {
      tabs: [...this.tabs.values()].map((tab) => this.toTabInfo(tab)),
      activeTabId: this.activeTabId,
      devMode: this.devMode,
      trustedHosts: [...this.trustedHosts],
      devToolsOpen,
      ...(this.agentActivity ? { agentActivity: this.agentActivity } : {}),
      ...(this.pendingApproval ? { pendingApproval: this.pendingApproval.request } : {}),
      ...(this.humanTakeover ? { humanTakeover: this.humanTakeover.info } : {}),
      consoleCount: consoleEntries.length,
      consoleErrorCount: consoleEntries.filter((entry) => entry.level === "error").length,
      networkCount: networkEntries.length,
      networkErrorCount: networkEntries.filter(
        (entry) => entry.failed || (typeof entry.status === "number" && entry.status >= 400),
      ).length,
    };
  }

  private emitState(): void {
    if (this.telemetryEmitTimer) {
      clearTimeout(this.telemetryEmitTimer);
      this.telemetryEmitTimer = undefined;
    }
    if (this.disposed) return;
    this.sendToRenderer("browser:state", this.getState());
  }

  private scheduleTelemetryEmit(): void {
    if (this.disposed || this.telemetryEmitTimer) return;
    this.telemetryEmitTimer = setTimeout(() => {
      this.telemetryEmitTimer = undefined;
      this.emitState();
    }, 80);
  }

  private reveal(urgent = false): void {
    if (this.disposed) return;
    this.sendToRenderer("browser:reveal", { urgent });
  }

  private toTabInfo(tab: ManagedTab): BrowserTabInfo {
    const wc = tab.view.webContents;
    const alive = Boolean(wc && !wc.isDestroyed());
    return {
      id: tab.id,
      url: tab.url,
      title: tab.title,
      loading: tab.loading,
      canGoBack: alive ? wc.navigationHistory.canGoBack() : false,
      canGoForward: alive ? wc.navigationHistory.canGoForward() : false,
      ...(tab.lastError ? { lastError: tab.lastError } : {}),
    };
  }

  private activeTab(): ManagedTab | undefined {
    if (this.activeTabId && this.tabs.has(this.activeTabId)) {
      return this.tabs.get(this.activeTabId);
    }
    const first = this.tabs.values().next().value;
    this.activeTabId = first?.id;
    return first;
  }

  private resolveTab(tabId?: string): ManagedTab {
    if (tabId) {
      const found = this.tabs.get(tabId);
      if (!found) throw new Error(`未找到标签页: ${tabId}`);
      return found;
    }
    return this.activeTab() ?? this.createTabInternal();
  }

  private liveWebContents(tab: ManagedTab): Electron.WebContents {
    const wc = tab.view.webContents;
    if (!this.tabs.has(tab.id) || !wc || wc.isDestroyed()) {
      throw new Error("标签页已关闭");
    }
    return wc;
  }

  private ensureBrowserSession() {
    const browserSession = session.fromPartition(BROWSER_PARTITION);
    browserSession.setPermissionRequestHandler((_wc, permission, callback) => {
      // Allow clipboard/fullscreen in user browser, deny dangerous hardware prompts silently unless needed.
      callback(permission === "clipboard-sanitized-write" || permission === "fullscreen");
    });
    return browserSession;
  }

  private createTabInternal(initialUrl?: string): ManagedTab {
    if (this.tabs.size >= MAX_TABS) {
      const oldest = this.tabs.keys().next().value;
      if (oldest) this.closeTabInternal(oldest);
    }

    const id = `tab-${randomUUID().slice(0, 8)}`;
    const view = new WebContentsView({
      webPreferences: {
        session: this.ensureBrowserSession(),
        sandbox: true,
        contextIsolation: true,
        nodeIntegration: false,
        webSecurity: true,
        allowRunningInsecureContent: false,
        plugins: false,
      },
    });

    const tab: ManagedTab = {
      id,
      view,
      url: initialUrl ?? "about:blank",
      title: initialUrl ? initialUrl : "New Tab",
      loading: false,
      canGoBack: false,
      canGoForward: false,
      refs: new Map(),
      consoleEntries: [],
      networkEntries: [],
      pendingRequests: new Map(),
      cdpHooked: false,
    };

    const wc = view.webContents;
    wc.setWindowOpenHandler(({ url }) => {
      try {
        const normalized = normalizeBrowserUrl(url);
        this.newTab(normalized).catch(() => undefined);
      } catch {
        /* Ignore disallowed popups. */
      }
      return { action: "deny" };
    });

    wc.on("will-navigate", (event, url) => {
      if (url === "about:blank") return;
      try {
        normalizeBrowserUrl(url);
      } catch {
        event.preventDefault();
        tab.lastError = `已阻止不安全协议跳转: ${url}`;
        this.emitState();
      }
    });

    wc.on("did-start-loading", () => {
      tab.loading = true;
      delete tab.lastError;
      this.emitState();
    });
    wc.on("did-stop-loading", () => {
      tab.loading = false;
      tab.canGoBack = wc.navigationHistory.canGoBack();
      tab.canGoForward = wc.navigationHistory.canGoForward();
      this.emitState();
    });
    wc.on("did-navigate", (_event, url) => {
      tab.url = url;
      tab.refs.clear();
      tab.canGoBack = wc.navigationHistory.canGoBack();
      tab.canGoForward = wc.navigationHistory.canGoForward();
      this.emitState();
    });
    wc.on("did-navigate-in-page", (_event, url) => {
      tab.url = url;
      tab.refs.clear();
      tab.canGoBack = wc.navigationHistory.canGoBack();
      tab.canGoForward = wc.navigationHistory.canGoForward();
      this.emitState();
    });
    wc.on("page-title-updated", (_event, title) => {
      tab.title = title || tab.url;
      this.emitState();
    });
    wc.on("did-fail-load", (_event, errorCode, errorDescription, validatedURL, isMainFrame) => {
      if (!isMainFrame || errorCode === -3) return; // -3 is ERR_ABORTED
      tab.loading = false;
      tab.lastError = `${errorDescription} (${errorCode}) - ${validatedURL}`;
      this.emitState();
    });
    wc.on("devtools-opened", () => this.emitState());
    wc.on("devtools-closed", () => this.emitState());

    this.hookCdpTelemetry(tab);
    this.tabs.set(id, tab);
    this.activeTabId = id;
    this.syncMountedView();
    if (initialUrl) {
      const normalized = normalizeBrowserUrl(initialUrl);
      tab.url = normalized;
    }
    this.emitState();
    return tab;
  }

  private async loadUrlTolerant(tab: ManagedTab, normalized: string): Promise<void> {
    const wc = tab.view.webContents;
    if (!this.tabs.has(tab.id) || !wc || wc.isDestroyed()) return;
    try {
      await wc.loadURL(normalized);
    } catch (error) {
      if (!this.tabs.has(tab.id) || !tab.view.webContents || tab.view.webContents.isDestroyed()) {
        return;
      }
      const code = (error as { code?: string; errno?: number } | null)?.code;
      const errno = (error as { code?: string; errno?: number } | null)?.errno;
      if (code === "ERR_ABORTED" || errno === -3) return;
      if (typeof errno === "number" && errno < 0) {
        if (!tab.lastError) {
          tab.lastError = error instanceof Error ? error.message : `${code ?? "ERR_FAILED"} (${errno})`;
          this.emitState();
        }
        return;
      }
      throw error;
    }
  }

  private hookCdpTelemetry(tab: ManagedTab): void {
    if (tab.cdpHooked) return;
    tab.cdpHooked = true;
    const dbg = tab.view.webContents.debugger;
    dbg.on("message", (_event, method, params) => {
      if (method === "Runtime.consoleAPICalled") {
        const rawType = String(params?.type ?? "log");
        const level: BrowserConsoleEntry["level"] =
          rawType === "warning"
            ? "warn"
            : rawType === "error" || rawType === "assert"
              ? "error"
              : rawType === "info"
                ? "info"
                : rawType === "debug"
                  ? "debug"
                  : "log";
        const args = Array.isArray(params?.args) ? params.args : [];
        const text = args
          .map((arg: { value?: unknown; description?: string }) =>
            arg.value !== undefined ? String(arg.value) : (arg.description ?? ""),
          )
          .join(" ")
          .slice(0, 2000);
        this.pushConsole(tab, {
          id: this.nextTelemetryId++,
          tabId: tab.id,
          level,
          text,
          timestamp: Date.now(),
        });
      } else if (method === "Runtime.exceptionThrown") {
        const details = params?.exceptionDetails;
        const text =
          details?.exception?.description || details?.text || "Uncaught exception";
        this.pushConsole(tab, {
          id: this.nextTelemetryId++,
          tabId: tab.id,
          level: "error",
          text: String(text).slice(0, 2000),
          timestamp: Date.now(),
          ...(typeof details?.url === "string" ? { url: details.url } : {}),
          ...(typeof details?.lineNumber === "number" ? { line: details.lineNumber + 1 } : {}),
        });
      } else if (method === "Network.requestWillBeSent") {
        const requestId = String(params?.requestId ?? "");
        const url = String(params?.request?.url ?? "");
        const methodName = String(params?.request?.method ?? "GET");
        if (!requestId || !url || url.startsWith("data:")) return;
        const entry: BrowserNetworkEntry = {
          id: this.nextTelemetryId++,
          tabId: tab.id,
          requestId,
          url: url.slice(0, 1000),
          method: methodName,
          resourceType: params?.type,
          timestamp: Date.now(),
        };
        tab.pendingRequests.set(requestId, { entryId: entry.id, startedAt: entry.timestamp });
        tab.networkEntries.push(entry);
        if (tab.networkEntries.length > MAX_TELEMETRY) {
          tab.networkEntries.splice(0, tab.networkEntries.length - MAX_TELEMETRY);
        }
        this.scheduleTelemetryEmit();
      } else if (method === "Network.responseReceived") {
        const requestId = String(params?.requestId ?? "");
        const pending = tab.pendingRequests.get(requestId);
        const entry = pending
          ? tab.networkEntries.find((item) => item.id === pending.entryId)
          : undefined;
        if (entry) {
          if (typeof params?.response?.status === "number") entry.status = params.response.status;
          if (typeof params?.response?.statusText === "string") entry.statusText = params.response.statusText;
          entry.durationMs = Date.now() - pending!.startedAt;
          this.scheduleTelemetryEmit();
        }
      } else if (method === "Network.loadingFailed") {
        const requestId = String(params?.requestId ?? "");
        const pending = tab.pendingRequests.get(requestId);
        const entry = pending
          ? tab.networkEntries.find((item) => item.id === pending.entryId)
          : undefined;
        if (entry) {
          entry.failed = true;
          entry.errorText = params?.errorText ? String(params.errorText) : "Failed";
          entry.durationMs = Date.now() - pending!.startedAt;
          this.scheduleTelemetryEmit();
        }
        tab.pendingRequests.delete(requestId);
      } else if (method === "Network.loadingFinished") {
        tab.pendingRequests.delete(String(params?.requestId ?? ""));
      }
    });
    void attachCdp(dbg).catch(() => undefined);
  }

  private pushConsole(tab: ManagedTab, entry: BrowserConsoleEntry): void {
    tab.consoleEntries.push(entry);
    if (tab.consoleEntries.length > MAX_TELEMETRY) {
      tab.consoleEntries.splice(0, tab.consoleEntries.length - MAX_TELEMETRY);
    }
    this.scheduleTelemetryEmit();
  }

  private syncMountedView(): void {
    const win = this.getWindow();
    if (!win || win.isDestroyed() || !win.webContents || win.webContents.isDestroyed?.()) return;
    let zoom = 1;
    try {
      zoom = win.webContents.getZoomFactor() || 1;
    } catch {
      return;
    }
    const active = this.activeTab();
    const shouldShow = Boolean(
      active &&
        this.bounds.visible &&
        this.bounds.width >= 4 &&
        this.bounds.height >= 4,
    );

    for (const tab of this.tabs.values()) {
      if (tab.id !== active?.id || !shouldShow) {
        if (this.mountedTabId === tab.id) {
          try {
            win.contentView.removeChildView(tab.view);
          } catch {
            /* Ignore if already removed. */
          }
          this.mountedTabId = undefined;
        }
        try {
          tab.view.setVisible(false);
        } catch {
          /* Ignore if view was destroyed. */
        }
      }
    }

    if (active && shouldShow) {
      if (active.view.webContents?.isDestroyed()) return;
      if (this.mountedTabId !== active.id) {
        try {
          win.contentView.addChildView(active.view);
          this.mountedTabId = active.id;
        } catch {
          return;
        }
      }
      active.view.setBounds({
        x: Math.round(this.bounds.x * zoom),
        y: Math.round(this.bounds.y * zoom),
        width: Math.max(1, Math.round(this.bounds.width * zoom)),
        height: Math.max(1, Math.round(this.bounds.height * zoom)),
      });
      active.view.setVisible(true);
    }
  }

  setBounds(bounds: BrowserBounds): void {
    const ownerId =
      typeof bounds.ownerId === "string" && bounds.ownerId.length > 0 ? bounds.ownerId : undefined;
    const visible = Boolean(bounds.visible);
    if (!visible) {
      if (ownerId && this.boundsOwnerId && ownerId !== this.boundsOwnerId) {
        return;
      }
      this.boundsOwnerId = undefined;
      this.bounds = { x: 0, y: 0, width: 0, height: 0, visible: false };
    } else {
      this.boundsOwnerId = ownerId;
      this.bounds = {
        x: Math.max(0, Number(bounds.x) || 0),
        y: Math.max(0, Number(bounds.y) || 0),
        width: Math.max(0, Number(bounds.width) || 0),
        height: Math.max(0, Number(bounds.height) || 0),
        visible: true,
        ...(ownerId ? { ownerId } : {}),
      };
    }
    this.syncMountedView();
  }

  private async newTabInternal(url?: string): Promise<ManagedTab> {
    const normalized = url ? normalizeBrowserUrl(url) : undefined;
    const tab = this.createTabInternal(normalized);
    if (normalized) {
      await this.loadUrlTolerant(tab, normalized);
      const wc = tab.view.webContents;
      if (this.tabs.has(tab.id) && wc && !wc.isDestroyed()) {
        await attachCdp(wc.debugger).catch(() => undefined);
      }
    }
    return tab;
  }

  async newTab(url?: string): Promise<BrowserStateSnapshot> {
    await this.newTabInternal(url);
    return this.getState();
  }

  async selectTab(tabId: string): Promise<BrowserStateSnapshot> {
    if (!this.tabs.has(tabId)) throw new Error(`未找到标签页: ${tabId}`);
    this.activeTabId = tabId;
    this.syncMountedView();
    this.emitState();
    return this.getState();
  }

  private closeTabInternal(tabId: string): void {
    const tab = this.tabs.get(tabId);
    if (!tab) return;
    try {
      tab.view.setVisible(false);
      tab.view.setBounds({ x: 0, y: 0, width: 0, height: 0 });
    } catch {}
    const win = this.getWindow();
    if (win && !win.isDestroyed()) {
      try {
        win.contentView.removeChildView(tab.view);
      } catch {}
      if (this.mountedTabId === tab.id) {
        this.mountedTabId = undefined;
      }
    }
    try {
      const wc = tab.view.webContents;
      if (wc && !wc.isDestroyed()) {
        if (wc.debugger.isAttached()) {
          wc.debugger.detach();
        }
        wc.close({ waitForBeforeUnload: false });
      }
    } catch {}
    this.tabs.delete(tabId);
    if (this.activeTabId === tabId) {
      this.activeTabId = [...this.tabs.keys()].at(-1);
    }
  }

  async closeTab(tabId: string): Promise<BrowserStateSnapshot> {
    this.closeTabInternal(tabId);
    this.syncMountedView();
    this.emitState();
    return this.getState();
  }

  private async navigateInternal(url: string, tabId?: string): Promise<ManagedTab> {
    const normalized = normalizeBrowserUrl(url);
    const tab = this.resolveTab(tabId);
    this.activeTabId = tab.id;
    tab.url = normalized;
    delete tab.lastError;
    this.syncMountedView();
    this.emitState();
    await this.loadUrlTolerant(tab, normalized);
    const wc = tab.view.webContents;
    if (this.tabs.has(tab.id) && wc && !wc.isDestroyed()) {
      await attachCdp(wc.debugger).catch(() => undefined);
    }
    return tab;
  }

  async navigate(url: string, tabId?: string): Promise<BrowserStateSnapshot> {
    await this.navigateInternal(url, tabId);
    return this.getState();
  }

  async back(tabId?: string): Promise<BrowserStateSnapshot> {
    const tab = this.resolveTab(tabId);
    const wc = tab.view.webContents;
    if (!wc || wc.isDestroyed()) return this.getState();
    if (wc.navigationHistory.canGoBack()) {
      wc.navigationHistory.goBack();
    }
    return this.getState();
  }

  async forward(tabId?: string): Promise<BrowserStateSnapshot> {
    const tab = this.resolveTab(tabId);
    const wc = tab.view.webContents;
    if (!wc || wc.isDestroyed()) return this.getState();
    if (wc.navigationHistory.canGoForward()) {
      wc.navigationHistory.goForward();
    }
    return this.getState();
  }

  async reload(tabId?: string): Promise<BrowserStateSnapshot> {
    const tab = this.resolveTab(tabId);
    const wc = tab.view.webContents;
    if (!wc || wc.isDestroyed()) return this.getState();
    wc.reload();
    return this.getState();
  }

  async stop(tabId?: string): Promise<BrowserStateSnapshot> {
    const tab = this.resolveTab(tabId);
    const wc = tab.view.webContents;
    if (!wc || wc.isDestroyed()) return this.getState();
    wc.stop();
    return this.getState();
  }

  setDevMode(enabled: boolean): BrowserStateSnapshot {
    this.devMode = Boolean(enabled);
    this.emitState();
    return this.getState();
  }

  toggleDevTools(tabId?: string): BrowserStateSnapshot {
    const tab = this.resolveTab(tabId);
    const wc = tab.view.webContents;
    if (!wc || wc.isDestroyed()) return this.getState();
    if (wc.isDevToolsOpened()) {
      wc.closeDevTools();
    } else {
      wc.openDevTools({ mode: "bottom" });
    }
    this.emitState();
    return this.getState();
  }

  getConsole(tabId?: string): BrowserConsoleEntry[] {
    const tab = tabId ? this.tabs.get(tabId) : this.activeTab();
    return tab ? [...tab.consoleEntries] : [];
  }

  getNetwork(tabId?: string): BrowserNetworkEntry[] {
    const tab = tabId ? this.tabs.get(tabId) : this.activeTab();
    return tab ? [...tab.networkEntries] : [];
  }

  clearTelemetry(tabId?: string): BrowserStateSnapshot {
    const tab = tabId ? this.tabs.get(tabId) : this.activeTab();
    if (tab) {
      tab.consoleEntries = [];
      tab.networkEntries = [];
      tab.pendingRequests.clear();
      this.emitState();
    }
    return this.getState();
  }

  resolveApproval(id: string, decision: "allow_once" | "allow_host" | "deny"): BrowserStateSnapshot {
    if (this.pendingApproval && this.pendingApproval.request.id === id) {
      const pending = this.pendingApproval;
      clearTimeout(pending.timer);
      this.pendingApproval = undefined;
      if (
        decision === "allow_host" &&
        pending.request.host &&
        pending.request.action !== "eval"
      ) {
        this.trustedHosts.add(pending.request.host);
      }
      this.emitState();
      pending.resolve(decision);
    }
    return this.getState();
  }

  resolveHumanTakeover(id: string, note?: string): BrowserStateSnapshot {
    if (this.humanTakeover && this.humanTakeover.info.id === id) {
      const takeover = this.humanTakeover;
      clearTimeout(takeover.timer);
      this.humanTakeover = undefined;
      this.emitState();
      takeover.resolve(note);
    }
    return this.getState();
  }

  private async requestAgentApproval(
    action: string,
    targetUrl: string,
    detail: string,
    sessionId?: string,
    signal?: AbortSignal,
  ): Promise<void> {
    const host = urlHost(targetUrl);
    if (
      !shouldRequireAgentApproval({
        action,
        url: targetUrl,
        devMode: this.devMode,
        trustedHosts: this.trustedHosts,
      })
    ) {
      return;
    }

    if (signal?.aborted) {
      throw new Error("浏览器操作已取消");
    }
    if (this.pendingApproval) {
      throw new Error("当前已有待确认的浏览器授权请求，请先在桌面端处理");
    }

    this.reveal(true);
    const request: BrowserApprovalRequest = {
      id: randomUUID(),
      action,
      url: targetUrl,
      host,
      detail,
      ...(sessionId ? { sessionId } : {}),
      createdAt: Date.now(),
    };

    const decision = await new Promise<"allow_once" | "allow_host" | "deny" | "aborted">(
      (resolve) => {
        let onAbort: (() => void) | undefined;
        const cleanup = () => {
          if (onAbort && signal) signal.removeEventListener("abort", onAbort);
        };
        const timer = setTimeout(() => {
          cleanup();
          if (this.pendingApproval?.request.id === request.id) {
            this.pendingApproval = undefined;
            this.emitState();
            resolve("deny");
          }
        }, APPROVAL_TIMEOUT_MS);
        onAbort = () => {
          clearTimeout(timer);
          cleanup();
          if (this.pendingApproval?.request.id === request.id) {
            this.pendingApproval = undefined;
            this.emitState();
            resolve("aborted");
          }
        };
        signal?.addEventListener("abort", onAbort, { once: true });
        this.pendingApproval = {
          request,
          resolve: (value) => {
            cleanup();
            resolve(value);
          },
          timer,
        };
        this.emitState();
      },
    );

    if (decision === "aborted") {
      throw new Error("浏览器操作已取消");
    }
    if (decision === "deny") {
      throw new Error(`用户拒绝了 Agent 在 ${host || targetUrl} 执行 ${action}`);
    }
  }

  async executeAgentAction(
    request: BrowserActionRequest,
    signal?: AbortSignal,
  ): Promise<BrowserActionResult> {
    if (signal?.aborted) {
      throw new Error("浏览器操作已取消");
    }
    if (request.action === "tabs" || request.action === "console" || request.action === "network") {
      return this.runReadOnlyAction(request);
    }
    let release!: () => void;
    const prev = this.actionQueue;
    this.actionQueue = new Promise<void>((resolve) => {
      release = resolve;
    });
    await prev;
    try {
      if (signal?.aborted) {
        throw new Error("浏览器操作已取消");
      }
      return await this.runAgentAction(request, signal);
    } finally {
      release();
    }
  }

  private runReadOnlyAction(request: BrowserActionRequest): BrowserActionResult {
    const params = request.params ?? {};
    const tabId = typeof params["tabId"] === "string" ? params["tabId"] : undefined;
    const str = (key: string): string | undefined =>
      typeof params[key] === "string" && params[key] !== "" ? (params[key] as string) : undefined;
    const num = (key: string): number | undefined =>
      typeof params[key] === "number" && Number.isFinite(params[key]) ? (params[key] as number) : undefined;
    const bool = (key: string): boolean => params[key] === true;

    if (request.action === "tabs") {
      return { ok: true, state: this.getState() };
    }
    const tab = this.resolveTab(tabId);
    if (request.action === "console") {
      const limit = Math.max(1, Math.min(200, num("limit") ?? 50));
      const level = str("level");
      const entries = tab.consoleEntries
        .filter((item) => !level || item.level === level)
        .slice(-limit);
      return { ok: true, tab: this.toTabInfo(tab), entries };
    }
    const limit = Math.max(1, Math.min(200, num("limit") ?? 50));
    const errorsOnly = bool("errorsOnly");
    const entries = tab.networkEntries
      .filter((item) => !errorsOnly || item.failed || (typeof item.status === "number" && item.status >= 400))
      .slice(-limit);
    return { ok: true, tab: this.toTabInfo(tab), entries };
  }

  private async runAgentAction(
    request: BrowserActionRequest,
    signal?: AbortSignal,
  ): Promise<BrowserActionResult> {
    if (request.action === "tabs" || request.action === "console" || request.action === "network") {
      return this.runReadOnlyAction(request);
    }
    const params = request.params ?? {};
    const tabId = typeof params["tabId"] === "string" ? params["tabId"] : undefined;
    const str = (key: string): string | undefined =>
      typeof params[key] === "string" && params[key] !== "" ? (params[key] as string) : undefined;
    const num = (key: string): number | undefined =>
      typeof params[key] === "number" && Number.isFinite(params[key]) ? (params[key] as number) : undefined;
    const bool = (key: string): boolean => params[key] === true;

    const activityDetail = str("url") ?? str("ref") ?? str("selector") ?? str("key") ?? str("reason");
    this.agentActivity = {
      action: request.action,
      ...(activityDetail ? { detail: activityDetail } : {}),
      ...(request.sessionId ? { sessionId: request.sessionId } : {}),
      startedAt: Date.now(),
    };
    this.emitState();

    try {
      switch (request.action) {
        case "open":
        case "navigate": {
          const rawUrl = str("url");
          if (!rawUrl) throw new Error("缺少 url 参数");
          const normalized = normalizeBrowserUrl(rawUrl);
          await this.requestAgentApproval(
            "navigate",
            normalized,
            `打开页面 ${normalized}`,
            request.sessionId,
            signal,
          );
          this.reveal();
          const tab = bool("newTab")
            ? await this.newTabInternal(normalized)
            : await this.navigateInternal(normalized, tabId);
          if (!this.tabs.has(tab.id)) {
            throw new Error("标签页在导航完成前已关闭");
          }
          if (tab.lastError) {
            return {
              ok: false,
              error: `页面加载失败: ${tab.lastError}`,
              loadError: tab.lastError,
              tab: this.toTabInfo(tab),
              state: this.getState(),
            };
          }
          return { ok: true, tab: this.toTabInfo(tab), state: this.getState() };
        }
        case "new_tab": {
          const rawUrl = str("url");
          if (rawUrl) {
            const normalized = normalizeBrowserUrl(rawUrl);
            await this.requestAgentApproval(
              "navigate",
              normalized,
              `新建标签页 ${normalized}`,
              request.sessionId,
              signal,
            );
          }
          this.reveal();
          const tab = await this.newTabInternal(rawUrl);
          if (rawUrl) {
            if (!this.tabs.has(tab.id)) {
              throw new Error("标签页在导航完成前已关闭");
            }
            if (tab.lastError) {
              return {
                ok: false,
                error: `页面加载失败: ${tab.lastError}`,
                loadError: tab.lastError,
                tab: this.toTabInfo(tab),
                state: this.getState(),
              };
            }
          }
          return { ok: true, tab: this.toTabInfo(tab), state: this.getState() };
        }
        case "select_tab": {
          const id = str("tabId");
          if (!id) throw new Error("缺少 tabId 参数");
          this.reveal();
          return { ok: true, state: await this.selectTab(id) };
        }
        case "close_tab": {
          const id = str("tabId") ?? this.activeTabId;
          if (!id) return { ok: true, state: this.getState() };
          return { ok: true, state: await this.closeTab(id) };
        }
        case "back":
          return { ok: true, state: await this.back(tabId) };
        case "forward":
          return { ok: true, state: await this.forward(tabId) };
        case "reload":
          return { ok: true, state: await this.reload(tabId) };
        case "stop":
          return { ok: true, state: await this.stop(tabId) };
        case "snapshot": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          const wc = this.liveWebContents(tab);
          const result = await captureSnapshot(wc.debugger, {
            interactiveOnly: bool("interactiveOnly"),
            maxNodes: num("maxNodes"),
          });
          tab.refs = result.refs;
          return {
            ok: true,
            tab: this.toTabInfo(tab),
            nodeCount: result.nodeCount,
            snapshot: result.text,
          };
        }
        case "click": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          if (tab.url && tab.url !== "about:blank") {
            await this.requestAgentApproval(
              "click",
              tab.url,
              `点击元素 ${str("ref") ?? str("selector") ?? ""}`,
              request.sessionId,
              signal,
            );
          }
          const wc = this.liveWebContents(tab);
          const pos = await clickTarget(wc.debugger, tab.refs, {
            ref: str("ref"),
            selector: str("selector"),
          });
          return { ok: true, ...pos, tab: this.toTabInfo(tab) };
        }
        case "type": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          const textValue = typeof params["text"] === "string" ? params["text"] : undefined;
          if (textValue === undefined) throw new Error("缺少 text 参数");
          if (tab.url && tab.url !== "about:blank") {
            await this.requestAgentApproval(
              "type",
              tab.url,
              `向元素输入内容 ${str("ref") ?? str("selector") ?? ""}`,
              request.sessionId,
              signal,
            );
          }
          const wc = this.liveWebContents(tab);
          await typeTarget(wc.debugger, tab.refs, {
            ref: str("ref"),
            selector: str("selector"),
            text: textValue,
            clear: bool("clear"),
            submit: bool("submit"),
          });
          return { ok: true, tab: this.toTabInfo(tab) };
        }
        case "press": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          const key = str("key");
          if (!key) throw new Error("缺少 key 参数");
          if (tab.url && tab.url !== "about:blank") {
            await this.requestAgentApproval("press", tab.url, `发送按键 ${key}`, request.sessionId, signal);
          }
          const wc = this.liveWebContents(tab);
          await pressKey(wc.debugger, key);
          return { ok: true, key };
        }
        case "scroll": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          const wc = this.liveWebContents(tab);
          await scrollPage(wc.debugger, {
            deltaX: num("deltaX"),
            deltaY: num("deltaY"),
            x: num("x"),
            y: num("y"),
          });
          return { ok: true };
        }
        case "select": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          const value = str("value");
          if (!value) throw new Error("缺少 value 参数");
          if (tab.url && tab.url !== "about:blank") {
            await this.requestAgentApproval("select", tab.url, `选择下拉选项 ${value}`, request.sessionId, signal);
          }
          const wc = this.liveWebContents(tab);
          const selected = await selectOption(wc.debugger, tab.refs, {
            ref: str("ref"),
            selector: str("selector"),
            value,
          });
          return { ok: true, selected };
        }
        case "wait": {
          const tab = this.resolveTab(tabId);
          const wc = this.liveWebContents(tab);
          const result = await waitForCondition(
            wc.debugger,
            {
              text: str("text"),
              selector: str("selector"),
              urlIncludes: str("urlIncludes"),
              ms: num("ms"),
              timeoutMs: num("timeoutMs"),
            },
            () => tab.url,
          );
          return { ok: true, ...result };
        }
        case "screenshot": {
          this.reveal();
          const tab = this.resolveTab(tabId);
          const wc = this.liveWebContents(tab);
          const shot = await captureScreenshot(wc.debugger);
          return {
            ok: true,
            tab: this.toTabInfo(tab),
            mimeType: shot.mimeType,
            dataBase64: shot.dataBase64,
          };
        }
        case "eval": {
          const tab = this.resolveTab(tabId);
          const expression = str("expression");
          if (!expression) throw new Error("缺少 expression 参数");
          await this.requestAgentApproval(
            "eval",
            tab.url || "about:blank",
            "在页面执行 JavaScript（外部站点或未开启 Dev 模式需要确认）",
            request.sessionId,
            signal,
          );
          const wc = this.liveWebContents(tab);
          const value = await evaluateJs(wc.debugger, expression);
          return { ok: true, value };
        }
        case "handoff": {
          const tab = this.resolveTab(tabId);
          const reason = str("reason") ?? "请用户在内置浏览器中完成登录或验证操作后点击“我已完成，继续”";
          this.reveal(true);
          if (this.humanTakeover) {
            throw new Error("当前已存在等待人工接管的浏览器操作");
          }
          if (signal?.aborted) {
            throw new Error("浏览器人工接管已取消");
          }
          const takeover: BrowserHumanTakeover = {
            id: randomUUID(),
            tabId: tab.id,
            url: tab.url,
            reason,
            createdAt: Date.now(),
          };
          const note = await new Promise<string | undefined>((resolve, reject) => {
            let onAbort: (() => void) | undefined;
            const cleanup = () => {
              if (onAbort && signal) signal.removeEventListener("abort", onAbort);
            };
            const timer = setTimeout(() => {
              cleanup();
              if (this.humanTakeover?.info.id === takeover.id) {
                this.humanTakeover = undefined;
                this.emitState();
                reject(new Error("等待用户人工接管超时"));
              }
            }, HANDOFF_TIMEOUT_MS);
            onAbort = () => {
              clearTimeout(timer);
              cleanup();
              if (this.humanTakeover?.info.id === takeover.id) {
                this.humanTakeover = undefined;
                this.emitState();
                reject(new Error("浏览器人工接管已取消"));
              }
            };
            signal?.addEventListener("abort", onAbort, { once: true });
            this.humanTakeover = {
              info: takeover,
              resolve: (value) => {
                cleanup();
                resolve(value);
              },
              reject: (err) => {
                cleanup();
                reject(err);
              },
              timer,
            };
            this.emitState();
          });
          return {
            ok: true,
            resumed: true,
            ...(note ? { note } : {}),
            ...(this.tabs.has(tab.id) ? { tab: this.toTabInfo(tab) } : { state: this.getState() }),
          };
        }
      }
    } finally {
      this.agentActivity = undefined;
      this.emitState();
    }
  }

  destroy(): void {
    this.disposed = true;
    if (this.telemetryEmitTimer) {
      clearTimeout(this.telemetryEmitTimer);
      this.telemetryEmitTimer = undefined;
    }
    if (this.pendingApproval) {
      clearTimeout(this.pendingApproval.timer);
      this.pendingApproval.resolve("deny");
      this.pendingApproval = undefined;
    }
    if (this.humanTakeover) {
      clearTimeout(this.humanTakeover.timer);
      const takeover = this.humanTakeover;
      this.humanTakeover = undefined;
      takeover.reject(new Error("内置浏览器已关闭"));
    }
    for (const tabId of [...this.tabs.keys()]) {
      this.closeTabInternal(tabId);
    }
  }
}
