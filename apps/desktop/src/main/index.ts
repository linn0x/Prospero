import { BotWorkQueue } from "./bot-work";
import type { WorkCommand } from "../shared/bot-work";
import { windowMenuRequest } from "../shared/window-menu";
import { popupWindowMenu } from "./window-menu";
import { existsSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync } from "node:fs";
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { networkInterfaces } from "node:os";
import { extname, isAbsolute, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { app, BrowserWindow, clipboard, dialog, ipcMain, Menu, nativeImage, nativeTheme, Notification, screen, shell, Tray } from "electron";
import type { MenuItemConstructorOptions, Rectangle } from "electron";
import type { DesktopSettings, JsonObject, SessionCreateInput, SessionPage, SessionPageRequest, WorkflowTemplate } from "../shared/types";
import { normalizeExternalUrl } from "../shared/external-url";
import { desktopSettingsPatch } from "../shared/desktop-settings";
import { accountModelsRequest, accountModelsResult, accountConfigRequest, accountConfigResult } from "../shared/account-features";
import { windowAppearance } from "../shared/window-appearance";
import { diffDesktopSnapshot, isEmptyDesktopSnapshotPatch } from "../shared/snapshot-patch";
import { isSessionLaunchWorkspace } from "../shared/session-launch-options";
import { supportsTerminalImagePaste } from "../shared/terminal-image-paste";
import { loginPath, resolveNodeExecutable } from "./host-environment.js";
import { DaemonRuntime } from "./daemon-runtime";
import { RustRuntime, TIMELINE_LONG_POLL_WAIT_MS } from "./rust-runtime";
import { RequestRegistry } from "./request-registry";
import { LegacyOrchestrationProjection } from "./legacy-orchestration-projection";
import { sessionInfoFromControl } from "./session-control";
import { StateStore } from "./state-store";
import { RemoteHostStore } from "./remote-host-store";
import { modelSourceRequest, modelSourceResult, sessionModelSourceSwitchRequest } from "../shared/model-sources";
import { botActionRequest, botActionResult } from "../shared/bots";
import {
  isSwarmMutationAction,
  swarmActionRequest,
  swarmActionResult,
  type SwarmAction,
  type SwarmChangedEvent,
  type SwarmScreenshotReadResult,
} from "../shared/swarm";
import { RemoteShellManager } from "./remote-shell-manager";
import { TerminalStreamBridge } from "./terminal-stream-bridge";
import { NativeGhosttyManager } from "./native-ghostty";
import { RemoteWorkspaces, RemoteWorkspaceStore } from "./remote-workspaces";
import { remoteDirectoryRequest } from "../shared/remote-workspaces";
import { ProjectTools } from "./project-tools";
import { BrowserManager } from "./browser-manager";
import { BrowserBridge } from "./browser-bridge";
import { defaultBackend, readBackendSelection, readRuntimeSwitch, runtimeBinaryAvailable, runtimeSwitchPath, saveBackendPreference } from "./runtime-switch";

const SAFE_ID = /^[A-Za-z0-9._:-]{1,160}$/;
const ORCHESTRATION_METHODS = new Set([
  "run.create", "run.complete", "run.abandon", "run.delete",
  "task.create", "task.cancel", "task.retry",
  "worker.start", "worker.stop",
  "graph.create", "graph.apply",
  "automation.start", "automation.pause",
  "worktree.inspect", "worktree.cleanup",
  "schedule.list", "schedule.get", "schedule.create", "schedule.update",
  "schedule.pause", "schedule.resume", "schedule.delete", "schedule.run",
]);
const INTERACTION_TYPES = new Set([
  "chat.send", "term.input", "term.resize", "permission.respond",
  "question.respond", "approval.policy.set", "chat.queue.remove", "chat.queue.guide",
]);
const ACCOUNT_METHODS = new Set([
  "agent.accounts.list", "agent.account.create", "agent.account.api.create",
  "agent.account.api.configure", "agent.account.api.test", "agent.account.rename", "agent.account.default",
  "agent.account.login", "agent.account.credential.set", "agent.account.logout",
  "agent.account.delete",
]);
const SMOKE_TEST = process.argv.includes("--smoke-test");
const SELF_CHECK = process.argv.includes("--self-check");
const REQUIRE_RUST_BACKEND = process.argv.includes("--require-rust-backend");
const START_HIDDEN = process.argv.includes("--background") || SMOKE_TEST;
const RUST_BIN_NAME = process.platform === "win32" ? "prosperod-rs.exe" : "prosperod-rs";
function resolveDefaultRustBinary(): string {
  if (process.env["PROSPERO_RUST_BINARY"]) return resolve(process.env["PROSPERO_RUST_BINARY"]);
  if (app.isPackaged) return resolve(process.resourcesPath, "runtime", RUST_BIN_NAME);
  const releaseCandidate = resolve(app.getAppPath(), "../../target/release", RUST_BIN_NAME);
  if (existsSync(releaseCandidate)) return releaseCandidate;
  const debugCandidate = resolve(app.getAppPath(), "../../target/debug", RUST_BIN_NAME);
  if (existsSync(debugCandidate)) return debugCandidate;
  return releaseCandidate;
}
const RUST_BINARY = resolveDefaultRustBinary();
const RUNTIME_SWITCH_PATH = resolve(process.env["PROSPERO_RUNTIME_SWITCH_FILE"] || runtimeSwitchPath(app.getPath("appData")));
const backendSelection = readBackendSelection(RUNTIME_SWITCH_PATH, app.isPackaged);
const RUST_BACKEND = backendSelection.backend === "rust";
const rustHome = resolve(process.env["PROSPERO_RUST_HOME"] || resolve(app.getPath("appData"), "Prospero Rust"));
const legacyHome = resolve(process.env["PROSPERO_HOME"] || resolve(app.getPath("home"), ".prospero"));
const rustDesktopHome = resolve(rustHome, "desktop");
if (RUST_BACKEND) {
  const source = resolve(legacyHome, "desktop.json");
  const target = resolve(rustDesktopHome, "desktop.json");
  if (!existsSync(target) && existsSync(source)) {
    try {
      mkdirSync(rustDesktopHome, { recursive: true });
      const raw = readFileSync(source, "utf8");
      JSON.parse(raw);
      writeFileSync(target, raw, { encoding: "utf8", mode: 0o600 });
    } catch {}
  }
}
const RUNTIME_NODE = resolveNodeExecutable();
const RUNTIME_PATH = loginPath(RUNTIME_NODE);
if (RUST_BACKEND) {
  const userData = resolve(rustHome, "electron");
  mkdirSync(userData, { recursive: true });
  app.setPath("userData", userData);
}
if (SMOKE_TEST) app.disableHardwareAcceleration();

let mainWindow: BrowserWindow | undefined;
let tray: Tray | undefined;
type QuitLifecycleState = "running" | "confirming_unload" | "tearing_down";
let quitState: QuitLifecycleState = "running";
const isQuitting = (): boolean => quitState !== "running";
let previousPendingInteractions = 0;
const sessionViewControllers = new Map<string, AbortController>();
const sessionPageRequests = new RequestRegistry();
let lastBroadcastSnapshot: ReturnType<StateStore["snapshot"]> | undefined;
let lastBroadcastWindowId: number | undefined;
let lastProgressBarKey: string | undefined;
let lastTrayDaemonKey: string | undefined;
let windowStateTimer: ReturnType<typeof setTimeout> | undefined;
let accountActionTail: Promise<void> = Promise.resolve();
function sendToMainWindow(channel: string, payload: unknown): boolean {
  const window = mainWindow;
  if (!window || window.isDestroyed()) return false;
  try {
    const contents = window.webContents;
    if (!contents || contents.isDestroyed()) return false;
    contents.send(channel, payload);
    return true;
  } catch {
    return false;
  }
}
const store = RUST_BACKEND ? new StateStore(resolve(rustHome, "desktop"), "api", { daemonBackend: backendSelection.backend }) : new StateStore(undefined, "files", { daemonBackend: backendSelection.backend });
const remoteHostStore = new RemoteHostStore(resolve(app.getPath("userData"), "remote-hosts.json"));
const remoteShellManager = new RemoteShellManager(remoteHostStore, (event) => {
  sendToMainWindow("remote-shell:event", event);
});
const remoteWorkspaces = new RemoteWorkspaces(new RemoteWorkspaceStore(resolve(app.getPath("userData"), "remote-workspaces.json")), remoteHostStore, remoteShellManager);
const publishRemoteWorkspaces = (): void => { sendToMainWindow("remote-workspace:changed", remoteWorkspaces.list()); };
const runtime = RUST_BACKEND ? new RustRuntime(store,
  RUST_BINARY,
  resolve(rustHome, "daemon"),
  {
    ...(RUNTIME_NODE ? { PROSPERO_NODE: RUNTIME_NODE } : {}),
    PROSPERO_LEGACY_HOME: legacyHome,
    ...(RUNTIME_PATH ? { PATH: RUNTIME_PATH } : {}),
  },
) : new DaemonRuntime(store);
const botWork = new BotWorkQueue(store.home, () => {
  if (!(runtime instanceof RustRuntime)) throw new Error("Parallel tasks require the Rust daemon");
  return runtime.botWorkClient();
}, change => sendToMainWindow("bots:work-changed", change), () => store.snapshot().projects);

const terminalStreamBridge = new TerminalStreamBridge((sessionId) => {
  if (!(runtime instanceof RustRuntime)) throw new Error("Terminal streaming is unavailable for this backend");
  return runtime.createTerminalStreamSocket(sessionId);
});
const browserManager = new BrowserManager(() => mainWindow, (channel, payload) => {
  sendToMainWindow(channel, payload);
});
const browserBridge = new BrowserBridge(
  browserManager,
  !SMOKE_TEST && !SELF_CHECK
    ? (RUST_BACKEND ? resolve(rustHome, "daemon", "browser-bridge.json") : resolve(legacyHome, "browser-bridge.json"))
    : undefined,
);
function shellEscapeClipboardPath(filePath: string): string {
  if (!filePath) return "";
  return /[^\w./:@~-]/.test(filePath) ? `'${filePath.replace(/'/g, "'\\''")}'` : filePath;
}

function readClipboardFilePaths(): string[] {
  try {
    const plist = clipboard.read("NSFilenamesPboardType");
    if (plist && plist.includes("<string>")) {
      const matches = [...plist.matchAll(/<string>([^<]+)<\/string>/g)]
        .map(match => match[1]?.trim())
        .filter((item): item is string => Boolean(item));
      if (matches.length > 0) return matches;
    }
  } catch {}
  try {
    const rawUrl = clipboard.read("public.file-url").trim();
    if (rawUrl.startsWith("file://") && !rawUrl.startsWith("file:///.file/id=")) {
      return [fileURLToPath(rawUrl)];
    }
  } catch {}
  return [];
}

const nativeGhosttyManager = new NativeGhosttyManager(
  app.getAppPath(),
  sessionId => {
    if (!(runtime instanceof RustRuntime)) throw new Error("Native terminals require the Rust daemon backend");
    return runtime.createTerminalStreamSocket(sessionId);
  },
  async sessionId => RUST_BACKEND && runtime instanceof RustRuntime && runtime.supportsTerminalStream(sessionId),
  (id, state) => { sendToMainWindow("native-terminal:state", { id, state }); },
  (id, message) => { sendToMainWindow("native-terminal:error", { id, message }); },
  (id, action) => { sendToMainWindow("native-terminal:shortcut", { id, action }); },
  (id, focused) => { sendToMainWindow("native-terminal:focus", { id, focused }); },
  id => {
    const filePaths = readClipboardFilePaths();
    if (filePaths.length > 0) {
      try {
        nativeGhosttyManager.inputText(id, filePaths.map(shellEscapeClipboardPath).join(" "));
        return true;
      } catch {
        return false;
      }
    }
    return sendToMainWindow("native-terminal:shortcut", { id, action: "paste-image" });
  },
  undefined,
  undefined,
  sessionId => {
    if (!(runtime instanceof RustRuntime)) throw new Error("Native terminals require the Rust daemon backend");
    return runtime.terminalSnapshot(sessionId);
  },
);
let daemonStartRequest: Promise<{ ok: boolean; error?: string }> | undefined;
function publishRuntimeSwitch(): void {
  store.setRuntimeSwitch(readRuntimeSwitch(RUNTIME_SWITCH_PATH, RUST_BACKEND ? "rust" : "legacy", backendSelection, {
    rustBinary: RUST_BINARY,
    rustAvailable: runtimeBinaryAvailable(RUST_BINARY),
    legacyAvailable: false,
    defaultBackend: defaultBackend(app.isPackaged),
  }));
}
publishRuntimeSwitch();

function switchBackend(next: "rust" | "legacy", previous: ReturnType<StateStore["snapshot"]>): void {
  if (backendSelection.forced) throw new Error("当前后端由 PROSPERO_BACKEND 环境变量指定，不能在应用内切换");
  if (next === "rust" && !runtimeBinaryAvailable(RUST_BINARY)) throw new Error(`Rust daemon 二进制不存在：${RUST_BINARY}`);
  if (next === previous.daemon.runtime?.backend) return;
  saveBackendPreference(RUNTIME_SWITCH_PATH, next);
  store.updateSettings({ daemonBackend: next });
  store.appendLog(`[desktop] switching daemon backend to ${next}; relaunch required\n`);
  store.flushLogs();
  app.relaunch({ args: process.argv.slice(1).filter(argument => argument !== "--require-rust-backend") });
  quitState = "tearing_down";
  app.exit(0);
}
const legacyProjection = new LegacyOrchestrationProjection(
  store.home,
  () => broadcastSnapshot(),
  (message) => store.appendLog(`[desktop] legacy orchestration projection failed: ${message}\n`),
);
const primaryInstance = app.requestSingleInstanceLock();
if (!primaryInstance) app.quit();
app.on("second-instance", () => {
  showMainWindow();
});

function enqueueAccountAction<T>(operation: () => Promise<T>): Promise<T> {
  const result = accountActionTail.then(operation, operation);
  accountActionTail = result.then(() => undefined, () => undefined);
  return result;
}

interface PersistedWindowState extends Rectangle {
  maximized?: boolean;
}

const DEFAULT_WINDOW_WIDTH = 1480;
const DEFAULT_WINDOW_HEIGHT = 920;
const MIN_WINDOW_WIDTH = 760;
const MIN_WINDOW_HEIGHT = 560;

function readWindowState(): PersistedWindowState | undefined {
  try {
    const value = JSON.parse(readFileSync(resolve(app.getPath("userData"), "window-state.json"), "utf8")) as Partial<PersistedWindowState>;
    if (![value.x, value.y, value.width, value.height].every((item) => typeof item === "number" && Number.isFinite(item))) return undefined;
    if (Number(value.width) <= 0 || Number(value.height) <= 0) return undefined;
    return value as PersistedWindowState;
  } catch {
    return undefined;
  }
}

function visibleWindowState(saved: PersistedWindowState | undefined): PersistedWindowState {
  const candidate = saved ?? screen.getPrimaryDisplay().workArea;
  const workArea = (saved ? screen.getDisplayMatching(candidate) : screen.getPrimaryDisplay()).workArea;
  const minWidth = Math.min(MIN_WINDOW_WIDTH, workArea.width);
  const minHeight = Math.min(MIN_WINDOW_HEIGHT, workArea.height);
  const width = Math.min(workArea.width, Math.max(minWidth, saved?.width ?? DEFAULT_WINDOW_WIDTH));
  const height = Math.min(workArea.height, Math.max(minHeight, saved?.height ?? DEFAULT_WINDOW_HEIGHT));
  const centeredX = workArea.x + Math.round((workArea.width - width) / 2);
  const centeredY = workArea.y + Math.round((workArea.height - height) / 2);
  const x = Math.min(workArea.x + workArea.width - width, Math.max(workArea.x, saved?.x ?? centeredX));
  const y = Math.min(workArea.y + workArea.height - height, Math.max(workArea.y, saved?.y ?? centeredY));
  return { x, y, width, height, ...(saved?.maximized ? { maximized: true } : {}) };
}

function persistWindowState(window: BrowserWindow): void {
  if (window.isDestroyed() || window.isFullScreen()) return;
  const bounds = window.getNormalBounds();
  try {
    writeFileSync(resolve(app.getPath("userData"), "window-state.json"), JSON.stringify({ ...bounds, maximized: window.isMaximized() } satisfies PersistedWindowState));
  } catch {
    // Window placement is a convenience; a read-only profile must not block shutdown.
  }
}

function scheduleWindowStateSave(window: BrowserWindow): void {
  if (windowStateTimer) clearTimeout(windowStateTimer);
  windowStateTimer = setTimeout(() => {
    windowStateTimer = undefined;
    persistWindowState(window);
  }, 250);
  windowStateTimer.unref();
}

function requireId(value: unknown, label: string): string {
  if (typeof value !== "string" || !SAFE_ID.test(value)) throw new Error(`${label} 无效`);
  return value;
}

function requireSelection(value: unknown, label: string, max: number): string {
  if (typeof value !== "string") throw new Error(`${label} 无效`);
  const selection = value.trim();
  if (!selection || selection.length > max || /[\u0000-\u001f\u007f]/.test(selection)) throw new Error(`${label} 无效`);
  return selection;
}

function requireObject(value: unknown): JsonObject {
  if (value === null || typeof value !== "object" || Array.isArray(value)) throw new Error("参数格式无效");
  return value as JsonObject;
}

function isMissingSessionError(error: unknown): boolean {
  return /(?:^|\b)(?:session_not_found|no such session)\b/i.test(
    error instanceof Error ? error.message : String(error),
  );
}

function boundedNonNegativeInteger(value: unknown, fallback = 0): number {
  return typeof value === "number" && Number.isFinite(value)
    ? Math.max(0, Math.floor(value))
    : fallback;
}

function optionalCursor(value: unknown, maximum = Number.MAX_SAFE_INTEGER): number | null {
  if (value === undefined || value === null) return null;
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0 || value > maximum) throw new Error("游标或分页数量无效");
  return value;
}

function sessionPageRequest(raw: unknown): SessionPageRequest {
  if (raw === undefined) return {};
  const request = requireObject(raw);
  const result: SessionPageRequest = {};
  if (request["requestId"] !== undefined) result.requestId = requireId(request["requestId"], "分页请求");
  if (request["workspace"] !== undefined) {
    if (!RUST_BACKEND) throw new Error("当前后端不支持工作区分页");
    result.workspace = requireSelection(request["workspace"], "工作区", 4096);
  }
  if (request["cursor"] !== undefined) result.cursor = requireSelection(request["cursor"], "游标", RUST_BACKEND ? 16384 : 512);
  if (request["query"] !== undefined) result.query = requireSelection(request["query"], "搜索词", 200);
  if (request["limit"] !== undefined) {
    if (!Number.isSafeInteger(request["limit"]) || Number(request["limit"]) < 1 || Number(request["limit"]) > 100) throw new Error("分页数量无效");
    result.limit = Number(request["limit"]);
  }
  if (request["terminal"] !== undefined) {
    if (typeof request["terminal"] !== "boolean") throw new Error("终态筛选无效");
    result.terminal = request["terminal"];
  }
  if (request["ids"] !== undefined) {
    if (!Array.isArray(request["ids"]) || request["ids"].length > 100) throw new Error("会话 ID 筛选无效");
    result.ids = [...new Set(request["ids"].map((id) => requireId(id, "会话")))];
  }
  return result;
}

function sessionPageFromControl(
  value: JsonObject | null,
  titleFor: (sessionId: string) => string | undefined = () => undefined,
): SessionPage {
  const payload = value ?? {};
  const items = Array.isArray(payload["items"])
    ? payload["items"].flatMap((item) => {
      try {
        const session = sessionInfoFromControl(item);
        const displayTitle = titleFor(session.id);
        return [displayTitle
          ? { ...session, title: displayTitle, displayTitle, preview: displayTitle }
          : session];
      } catch { return []; }
    })
    : [];
  return {
    items,
    ...(typeof payload["nextCursor"] === "string" && payload["nextCursor"].length <= 512
      ? { nextCursor: payload["nextCursor"] }
      : {}),
    total: boundedNonNegativeInteger(payload["total"], items.length),
    active: boundedNonNegativeInteger(payload["active"]),
    terminal: boundedNonNegativeInteger(payload["terminal"]),
  };
}

function applyTheme(settings: DesktopSettings): void {
  nativeTheme.themeSource = settings.theme;
  const dark = nativeTheme.shouldUseDarkColors;
  const appearance = windowAppearance(process.platform, nativeTheme);
  if (mainWindow && !mainWindow.isDestroyed()) {
    // setTitleBarOverlay 只存在于 Windows/Linux —— macOS 上窗口控件是系统画的
    // 红黄绿,没有可着色的 overlay。不加这个判断,每次切换主题都会抛
    // "setTitleBarOverlay is not a function",而它发生在主进程里,
    // 界面上只会看到一条没头没尾的报错。
    if (process.platform !== "darwin") {
      mainWindow.setTitleBarOverlay({
        color: dark ? "#111a29" : "#fbfdff",
        symbolColor: dark ? "#eeeef0" : "#202024",
        height: 44,
      });
    }
    if (process.platform === "darwin") mainWindow.setVibrancy(appearance.nativeGlass ? "sidebar" : null);
    mainWindow.setBackgroundColor(appearance.nativeGlass ? "#00000000" : (dark ? "#0f1624" : "#f3f6fb"));
    sendToMainWindow("appearance:changed", appearance);
  }
}

function broadcastSnapshot(snapshot: ReturnType<StateStore["snapshot"]> = store.snapshot()): void {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  if (snapshot === lastBroadcastSnapshot && mainWindow.id === lastBroadcastWindowId) return;
  const patch = mainWindow.id === lastBroadcastWindowId
    ? diffDesktopSnapshot(lastBroadcastSnapshot, snapshot)
    : diffDesktopSnapshot(undefined, snapshot);
  lastBroadcastSnapshot = snapshot;
  lastBroadcastWindowId = mainWindow.id;
  if (isEmptyDesktopSnapshotPatch(patch)) return;
  if (!sendToMainWindow("snapshot:changed", patch)) return;
  const pending = snapshot.daemon.sessions.reduce((total, session) => total + (session.pendingPermissions ?? 0) + (session.pendingQuestions ?? 0), 0);
  const active = snapshot.daemon.sessions.some((session) => session.status === "running" || session.status === "starting");
  const progressValue = pending > 0 ? 1 : active ? 2 : -1;
  const progressMode = pending > 0 ? "paused" : active ? "indeterminate" : "none";
  const progressBarKey = `${mainWindow.id}:${String(progressValue)}:${progressMode}`;
  if (progressBarKey !== lastProgressBarKey) {
    lastProgressBarKey = progressBarKey;
    mainWindow.setProgressBar(progressValue, { mode: progressMode });
  }
  if (pending > previousPendingInteractions) {
    mainWindow.flashFrame(true);
    if (Notification.isSupported()) new Notification({ title: "Prospero 等待你的处理", body: `${String(pending)} 个审批或问题需要处理`, silent: false }).show();
  }
  previousPendingInteractions = pending;
  const nextTrayDaemonKey = `${String(runtime.managed)}:${String(snapshot.daemon.running)}`;
  if (nextTrayDaemonKey !== lastTrayDaemonKey) {
    refreshTrayMenu();
  }
}

function createWindow(): BrowserWindow {
  const dark = nativeTheme.shouldUseDarkColors;
  const appearance = windowAppearance(process.platform, nativeTheme);
  const placement = visibleWindowState(readWindowState());
  const display = screen.getDisplayMatching(placement);
  const window = new BrowserWindow({
    x: placement.x,
    y: placement.y,
    width: placement.width,
    height: placement.height,
    minWidth: Math.min(MIN_WINDOW_WIDTH, display.workArea.width),
    minHeight: Math.min(MIN_WINDOW_HEIGHT, display.workArea.height),
    show: false,
    // macOS:窗口底色留空,让侧栏透出系统的毛玻璃(vibrancy)。其它平台没有这个
    // 材质,仍用实色,否则窗口会是透明的。
    backgroundColor: appearance.nativeGlass ? "#00000000" : (dark ? "#0f1624" : "#f3f6fb"),
    ...(appearance.nativeGlass
      ? {
        // sidebar 材质就是访达/邮件左栏那一档模糊。visualEffectState: "active"
        // 让窗口失焦时也保持材质 —— 否则切到别的应用,侧栏会突然塌成一块灰。
        vibrancy: "sidebar" as const,
        visualEffectState: "active" as const,
      }
      : {}),
    title: "Prospero",
    // titleBarOverlay 只对 Windows/Linux 生效,macOS 传了也会被忽略。
    titleBarStyle: process.platform === "darwin" ? "hiddenInset" : "hidden",
    ...(process.platform === "darwin"
      ? { trafficLightPosition: { x: 14, y: 16 } }
      : { titleBarOverlay: { color: dark ? "#111a29" : "#fbfdff", symbolColor: dark ? "#eeeef0" : "#202024", height: 44 } }),
    webPreferences: {
      preload: resolve(__dirname, "../preload/index.js"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true,
      webSecurity: true,
      allowRunningInsecureContent: false,
      spellcheck: false,
    },
  });
  const contents = window.webContents;
  const contentsId = contents.id;

  window.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
  window.webContents.on("will-prevent-unload", event => {
    const choice = dialog.showMessageBoxSync(window, { type: "warning", title: "尚未保存的修改 / Unsaved changes", message: "文件编辑尚未保存，是否丢弃并继续？\nDiscard unsaved file edits and continue?", buttons: ["取消 / Cancel", "丢弃 / Discard"], defaultId: 0, cancelId: 0, noLink: true });
    if (choice === 1) event.preventDefault();
    else quitState = "running";
  });
  if (SMOKE_TEST) {
    window.setOpacity(0);
    window.webContents.on("console-message", (details) => process.stderr.write(`[renderer:${details.level}] ${details.message}\n`));
  }
  window.webContents.on("will-navigate", (event) => event.preventDefault());
  // A reload keeps the same WebContents instance.  Release its old stream
  // lease before the replacement renderer can attach, rather than waiting for
  // garbage collection to close the transferred port.
  contents.on("did-start-navigation", (_event, _url, _inPlace, isMainFrame) => {
    if (isMainFrame) {
      terminalStreamBridge.closeAllForId(contentsId);
      nativeGhosttyManager.closeAllForContents(contentsId);
      browserManager.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false });
    }
  });
  contents.on("render-process-gone", () => { sessionPageRequests.cancelAll(); terminalStreamBridge.closeAllForId(contentsId); nativeGhosttyManager.closeAllForContents(contentsId); browserManager.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false }); });
  contents.once("destroyed", () => { sessionPageRequests.cancelAll(); terminalStreamBridge.closeAllForId(contentsId); nativeGhosttyManager.closeAllForContents(contentsId); browserManager.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false }); });
  window.webContents.session.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
  window.webContents.session.setPermissionCheckHandler(() => false);
  window.once("ready-to-show", () => { if (!START_HIDDEN) window.show(); });
  if (placement.maximized) window.maximize();
  window.on("move", () => scheduleWindowStateSave(window));
  window.on("resize", () => scheduleWindowStateSave(window));
  window.on("close", (event) => {
    persistWindowState(window);
    if (!isQuitting() && store.settingsSnapshot().minimizeToTray) {
      event.preventDefault();
      window.hide();
    }
  });
  window.on("closed", () => {
    const shouldQuitApp = !isQuitting() && !store.settingsSnapshot().minimizeToTray;
    terminalStreamBridge.closeAllForId(contentsId);
    nativeGhosttyManager.closeAllForContents(contentsId);
    if (mainWindow === window) mainWindow = undefined;
    teardownDesktopSubsystems();
    if (shouldQuitApp) {
      app.quit();
    }
  });

  if (process.env["ELECTRON_RENDERER_URL"]) {
    void window.loadURL(process.env["ELECTRON_RENDERER_URL"]);
  } else {
    void window.loadFile(resolve(__dirname, "../renderer/index.html"));
  }
  return window;
}

function showMainWindow(): void {
  if (!mainWindow || mainWindow.isDestroyed()) mainWindow = createWindow();
  const window = mainWindow;
  const reveal = (): void => {
    if (window.isDestroyed()) return;
    if (window.isMinimized()) window.restore();
    window.show();
    window.focus();
  };
  if (window.webContents.isLoading()) window.once("ready-to-show", reveal);
  else reveal();
  void ensureDaemonStarted();
}

async function ensureDaemonStarted(): Promise<{ ok: boolean; error?: string }> {
  if (!store.settingsSnapshot().startDaemonOnLaunch) return { ok: true };
  if (store.snapshot().daemon.running || runtime.managed) return { ok: true };
  daemonStartRequest ??= runtime.start().then((result) => {
    if (result.ok) void refreshAccounts();
    return result;
  }).finally(() => {
    daemonStartRequest = undefined;
  });
  return daemonStartRequest;
}

function createTray(): void {
  if (tray) return;
  const iconPath = app.isPackaged
    ? resolve(process.resourcesPath, "assets", "AppIcon.png")
    : resolve(app.getAppPath(), "..", "shell", "Resources", "AppIcon-1024.png");
  const source = nativeImage.createFromPath(iconPath);
  if (source.isEmpty()) return;
  // macOS 菜单栏图标必须是模板图:系统按明暗自动反色。不标记的话深色菜单栏上
  // 会挂着一块彩色方块,和其它菜单栏项格格不入。
  // macOS 会从原图创建适合当前菜单栏 scale factor 的 image representation。
  // 先缩成单一 16px 位图会让 Retina 菜单栏只能插值放大，笔画明显发糊。
  const icon = process.platform === "darwin"
    ? source
    : source.resize({ width: 16, height: 16 });
  if (process.platform === "darwin") icon.setTemplateImage(true);
  tray = new Tray(icon);
  tray.setToolTip("Prospero · Agent 工作台");
  refreshTrayMenu();
  tray.on("double-click", showMainWindow);
}

function refreshTrayMenu(): void {
  if (!tray) return;
  const managed = runtime.managed;
  const running = store.snapshot().daemon.running;
  lastTrayDaemonKey = `${String(managed)}:${String(running)}`;
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: "打开 Prospero", click: showMainWindow },
    { label: "启动 daemon", click: () => void runtime.start() },
    { label: "重启 daemon", click: () => void runtime.restart(), enabled: managed || running },
    { type: "separator" },
    { label: "退出", click: () => { quitState = "confirming_unload"; app.quit(); } },
  ]));
}

/** 拉取账号列表并写进 store。失败不打扰用户:界面上会退化成"没有可用账号"。 */
async function refreshAccounts(): Promise<void> {
  try {
    const result = await runtime.request("/_prospero/control/accounts", {
      method: "POST",
      body: { type: "agent.accounts.list", requestId: randomUUID() },
    });
    if (Array.isArray(result?.["accounts"])) store.setAccounts(result["accounts"]);
  } catch { /* daemon 还没准备好或账号服务不可用,下次打开对话框时会再拉一次 */ }
}

function installApplicationMenu(): void {
  if (process.platform !== "darwin") { Menu.setApplicationMenu(null); return; }
  const template: MenuItemConstructorOptions[] = [
    {
      label: app.name,
      submenu: [
        { role: "about" },
        { type: "separator" },
        { role: "services" },
        { type: "separator" },
        { role: "hide" },
        { role: "hideOthers" },
        { role: "unhide" },
        { type: "separator" },
        { role: "quit" },
      ],
    },
    {
      role: "editMenu",
      submenu: [
        { role: "undo" }, { role: "redo" }, { type: "separator" },
        { role: "cut" },
        { role: "copy", registerAccelerator: false },
        { role: "paste" },
        { role: "pasteAndMatchStyle" },
        { role: "delete" },
        { role: "selectAll", registerAccelerator: false },
      ],
    },
    {
      role: "viewMenu",
      submenu: [
        ...(app.isPackaged ? [] : [{ role: "reload" as const }, { role: "toggleDevTools" as const }, { type: "separator" as const }]),
        { role: "resetZoom" }, { role: "zoomIn" }, { role: "zoomOut" },
        { type: "separator" }, { role: "togglefullscreen" },
      ],
    },
    { role: "windowMenu" },
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

async function runDesktopSelfCheck(window: BrowserWindow): Promise<void> {
  const smoke = SMOKE_TEST;
  const screenshotArg = process.argv.find((argument) => argument.startsWith("--screenshot="));
  if (!smoke && !screenshotArg) return;
  if (window.webContents.isLoading()) {
    await new Promise<void>((done) => window.webContents.once("did-finish-load", () => done()));
  }
  await new Promise((done) => setTimeout(done, 600));
  const bridgeReady = await window.webContents.executeJavaScript("typeof window.prospero?.getSnapshot === 'function'") as boolean;
  if (!bridgeReady) throw new Error("preload bridge is unavailable");
  if (smoke && REQUIRE_RUST_BACKEND) {
    const runtimeState = await window.webContents.executeJavaScript(`window.prospero.getSnapshot().then(snapshot => snapshot.daemon.runtime)`) as { backend?: string } | undefined;
    if (runtimeState?.backend !== "rust") throw new Error(`desktop smoke expected Rust backend: ${JSON.stringify(runtimeState)}`);
    process.stdout.write(`Prospero runtime backend: ${JSON.stringify(runtimeState)}\n`);
  }
  if (screenshotArg) {
    const screenshotView = process.argv.find((argument) => argument.startsWith("--screenshot-view="))?.slice("--screenshot-view=".length);
    if (screenshotView === "settings") {
      await window.webContents.executeJavaScript(`Array.from(document.querySelectorAll('[data-sidebar="menu-button"]')).find((button) => button.textContent?.includes('设置') || button.textContent?.includes('Settings'))?.click()`);
      const settingsReady = await window.webContents.executeJavaScript(`new Promise((resolve) => { const started = Date.now(); const check = () => document.querySelector('.settings-shell') ? resolve(true) : Date.now() - started > 5_000 ? resolve(false) : setTimeout(check, 100); check(); })`) as boolean;
      if (!settingsReady) throw new Error("settings page did not finish loading");
      await new Promise((done) => setTimeout(done, 250));
    }
    if (screenshotView === "workspaces") {
      const workspaceReady = await window.webContents.executeJavaScript(`(async () => {
        const wait = (ms) => new Promise((done) => setTimeout(done, ms));
        let session = document.querySelector('.workspace-session-link');
        if (!session) {
          document.querySelector('.workspace-project-button')?.click();
          await wait(180);
          session = document.querySelector('.workspace-session-link');
        }
        if (!session) return false;
        session.click();
        const started = Date.now();
        while (!document.querySelector('.workspace-tab-main')) {
          if (Date.now() - started > 5_000) return false;
          await wait(100);
        }
        await wait(250);
        return true;
      })()` ) as boolean;
      if (!workspaceReady) throw new Error("workspace page did not finish loading");
      const workspaceStyles = await window.webContents.executeJavaScript(`(() => {
        const inspect = (selector) => {
          const element = document.querySelector(selector);
          if (!element) return { found: false };
          const style = getComputedStyle(element);
          const svg = element.querySelector('svg');
          const svgRect = svg?.getBoundingClientRect();
          return {
            found: true,
            borderWidth: style.borderWidth,
            boxShadow: style.boxShadow,
            padding: style.padding,
            svgWidth: svgRect?.width ?? 0,
            svgHeight: svgRect?.height ?? 0,
            svgClass: svg?.getAttribute('class') ?? '',
          };
        };
        const result = {
          sessionPin: inspect('[data-testid="workspace-session-pin"]'),
          tabMain: inspect('.workspace-tab-main'),
          tabPin: inspect('[data-testid="workspace-tab-pin"]'),
          tabClose: inspect('[data-testid="workspace-tab-close"]'),
          agentLogo: inspect('.workspace-session-link .session-agent-icon'),
        };
        const controls = [result.sessionPin, result.tabMain, result.tabPin, result.tabClose];
        return {
          ...result,
          healthy: controls.every((item) => item.found && item.borderWidth === '0px' && item.boxShadow === 'none' && item.svgWidth >= 12 && item.svgHeight >= 12)
            && result.agentLogo.found && result.agentLogo.svgClass.includes('agent-logo'),
        };
      })()`);
      if (!workspaceStyles.healthy) throw new Error(`workspace chrome rendering failed: ${JSON.stringify(workspaceStyles)}`);
      process.stdout.write(`Prospero workspace styles: ${JSON.stringify(workspaceStyles)}\n`);
    }
    const path = screenshotArg.slice("--screenshot=".length);
    if (!isAbsolute(path)) throw new Error("screenshot path must be absolute");
    writeFileSync(path, (await window.webContents.capturePage()).toPNG());
  }
  const sidebarMenuCheck = await window.webContents.executeJavaScript(`(async () => {
    const openAndCheck = async (selector) => {
      const trigger = document.querySelector(selector);
      if (!trigger) return { selector, skipped: false, found: false, popup: false, healthyRoot: Boolean(document.querySelector('#root')?.childElementCount) };
      trigger.click();
      await new Promise((done) => setTimeout(done, 120));
      const popup = document.querySelector('[data-slot="dropdown-menu-content"]');
      const root = document.querySelector('#root');
      const healthyRoot = Boolean(root && root.childElementCount > 0);
      trigger.click();
      await new Promise((done) => setTimeout(done, 60));
      return { selector, skipped: false, found: true, popup: Boolean(popup), healthyRoot };
    };
    const mobileViewport = matchMedia('(max-width: 767px)').matches;
    let sidebar;
    let rail;
    let mobileTrigger;
    const controlsStarted = Date.now();
    do {
      sidebar = document.querySelector('[data-slot="sidebar"][data-state]');
      rail = document.querySelector('[data-testid="sidebar-rail"]');
      mobileTrigger = document.querySelector('[data-slot="sidebar-trigger"]');
      const controlsReady = mobileViewport
        ? Boolean(mobileTrigger && !sidebar)
        : Boolean(sidebar && rail);
      if (controlsReady || Date.now() - controlsStarted > 2_000) break;
      await new Promise((done) => setTimeout(done, 50));
    } while (true);
    let sidebarToggle;
    if (!mobileViewport && sidebar && rail) {
      // Compact desktop layouts intentionally start in icon mode. Expand them
      // before exercising controls that are hidden while collapsed.
      if (sidebar.getAttribute('data-state') === 'collapsed') {
        rail.click();
        await new Promise((done) => setTimeout(done, 240));
      }
      const before = sidebar.getAttribute('data-state') ?? '';
      rail.click();
      await new Promise((done) => setTimeout(done, 240));
      const after = sidebar.getAttribute('data-state') ?? '';
      rail.click();
      await new Promise((done) => setTimeout(done, 240));
      const restored = sidebar.getAttribute('data-state') ?? '';
      sidebarToggle = { mode: 'desktop', found: true, before, after, restored, ready: restored };
    } else {
      // A hosted runner can constrain the 760px minimum window below the
      // component's 768px mobile breakpoint. Exercise the sheet trigger in
      // that layout and leave the sheet open for the menu checks below.
      const mobileState = () => {
        const panel = document.querySelector('[data-slot="sidebar"][data-mobile="true"]');
        if (!panel) return 'closed';
        const state = panel.getAttribute('data-state');
        if (state === 'open' || state === 'closed') return state;
        const style = getComputedStyle(panel);
        const rect = panel.getBoundingClientRect();
        return style.display !== 'none' && style.visibility !== 'hidden' && rect.width > 0 && rect.height > 0 ? 'open' : 'closed';
      };
      const before = mobileState();
      if (before !== 'open') mobileTrigger?.click();
      const openStarted = Date.now();
      while (mobileState() !== 'open' && Date.now() - openStarted <= 1_000) {
        await new Promise((done) => setTimeout(done, 50));
      }
      const after = mobileState();
      // The modal sheet makes the page root inert while open, so its original
      // trigger cannot be used as a close control. Keep it open for the menu,
      // footer and daemon interactions that follow.
      sidebarToggle = { mode: 'mobile', found: Boolean(mobileTrigger), before, after, ready: mobileState() };
    }
    const contextTrigger = document.querySelector('[data-slot="context-menu-trigger"]');
    let context = { skipped: !contextTrigger, popup: false, healthyRoot: Boolean(document.querySelector('#root')?.childElementCount) };
    if (contextTrigger) {
      const bounds = contextTrigger.getBoundingClientRect();
      contextTrigger.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, clientX: bounds.left + 8, clientY: bounds.top + 8 }));
      await new Promise((done) => setTimeout(done, 120));
      context = { skipped: false, popup: Boolean(document.querySelector('[data-slot="context-menu-content"]')), healthyRoot: Boolean(document.querySelector('#root')?.childElementCount) };
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    }
    const group = await openAndCheck('[data-testid="workspace-more"]');
    const directoryButton = document.querySelector('.workspace-project-button');
    const directoryCount = directoryButton?.querySelector('.workspace-session-count');
    directoryButton?.focus();
    await new Promise((done) => setTimeout(done, 60));
    const directoryFocus = directoryButton && directoryCount
      ? { skipped: false, countOpacity: getComputedStyle(directoryCount).opacity }
      : { skipped: true, countOpacity: '' };
    directoryButton?.blur();
    const pinFixture = document.createElement('div');
    pinFixture.className = 'prospero-sidebar';
    pinFixture.style.cssText = 'position:fixed;left:-10000px;top:0;';
    pinFixture.innerHTML = '<div data-sidebar="menu-item"><button class="session-pin-action is-pinned"></button></div><div class="workspace-session-item"><button class="workspace-session-pin is-pinned"></button></div>';
    document.body.append(pinFixture);
    const pinnedAreaPin = pinFixture.querySelector('.session-pin-action');
    const workspacePin = pinFixture.querySelector('.workspace-session-pin');
    const pinVisibility = {
      pinnedAreaOpacity: pinnedAreaPin ? getComputedStyle(pinnedAreaPin).opacity : '',
      workspaceOpacity: workspacePin ? getComputedStyle(workspacePin).opacity : '',
    };
    pinFixture.remove();
    const footerItems = Array.from(document.querySelectorAll('.sidebar-footer-actions > [data-sidebar="menu-item"]'));
    const footerRects = footerItems.map((item) => item.getBoundingClientRect());
    const footer = {
      count: footerItems.length,
      sameRow: footerRects.length === 2 && Math.abs(footerRects[0].top - footerRects[1].top) < 1,
      daemonText: footerItems[0]?.textContent ?? '',
    };
    return {
      group,
      rail: sidebarToggle,
      viewport: { width: innerWidth, mobile: mobileViewport },
      context,
      directoryFocus,
      pinVisibility,
      footer,
    };
  })()`) as { group: { skipped: boolean; found: boolean; popup: boolean; healthyRoot: boolean }; rail: { mode: "desktop" | "mobile"; found: boolean; before: string; after: string; restored?: string; ready: string }; viewport: { width: number; mobile: boolean }; context: { skipped: boolean; popup: boolean; healthyRoot: boolean }; directoryFocus: { skipped: boolean; countOpacity: string }; pinVisibility: { pinnedAreaOpacity: string; workspaceOpacity: string }; footer: { count: number; sameRow: boolean; daemonText: string } };
  const sidebarToggleReady = sidebarMenuCheck.rail.mode === "desktop"
    ? sidebarMenuCheck.rail.found && sidebarMenuCheck.rail.before !== sidebarMenuCheck.rail.after && sidebarMenuCheck.rail.before === sidebarMenuCheck.rail.restored && sidebarMenuCheck.rail.ready === "expanded"
    : sidebarMenuCheck.rail.found && (sidebarMenuCheck.rail.before === "open" || sidebarMenuCheck.rail.after === "open") && sidebarMenuCheck.rail.ready === "open";
  const sidebarMenusReady = sidebarMenuCheck.group.found && sidebarMenuCheck.group.popup && sidebarMenuCheck.group.healthyRoot
    && sidebarToggleReady
    && (sidebarMenuCheck.context.skipped || (sidebarMenuCheck.context.popup && sidebarMenuCheck.context.healthyRoot))
    && (sidebarMenuCheck.directoryFocus.skipped || Number(sidebarMenuCheck.directoryFocus.countOpacity) >= 0.99)
    && Number(sidebarMenuCheck.pinVisibility.pinnedAreaOpacity) >= 0.99
    && Number(sidebarMenuCheck.pinVisibility.workspaceOpacity) >= 0.99
    && sidebarMenuCheck.footer.count === 2 && sidebarMenuCheck.footer.sameRow
    && !sidebarMenuCheck.footer.daemonText.includes("127.0.0.1");
  if (!sidebarMenusReady) throw new Error(`workspace sidebar menu interaction failed: ${JSON.stringify(sidebarMenuCheck)}`);
  if (smoke) process.stdout.write(`Prospero desktop interactions: ${JSON.stringify(sidebarMenuCheck)}\n`);
  if (smoke) {
    // Inspect the built renderer, not a stylesheet fixture: one opaque ancestor
    // is enough to hide native vibrancy despite all the intended CSS being present.
    const material = await window.webContents.executeJavaScript(`(() => {
      const color = (selector) => { const element = document.querySelector(selector); return element ? getComputedStyle(element).backgroundColor : null; };
      return { nativeGlass: document.documentElement.dataset.nativeGlass === 'true',
        body: color('body'), shell: color('.prospero-shell'), main: color('.prospero-main'),
        content: color('.main-viewport'), sidebar: color('[data-slot="sidebar-inner"]'), topbar: color('.desktop-topbar') };
    })()`) as { nativeGlass: boolean; body: string; shell: string; main: string; content: string; sidebar: string | null; topbar: string | null };
    const transparent = "rgba(0, 0, 0, 0)";
    if (material.nativeGlass !== windowAppearance(process.platform, nativeTheme).nativeGlass ||
      (material.nativeGlass && [material.body, material.shell, material.main].some((color) => color !== transparent)) ||
      material.content === transparent) throw new Error(`desktop material background chain failed: ${JSON.stringify(material)}`);
    process.stdout.write(`Prospero desktop material: ${JSON.stringify(material)}\n`);
  }
  if (smoke) {
    window.showInactive();
    await new Promise((done) => setTimeout(done, 120));
    const pinnedTarget = await window.webContents.executeJavaScript(`(() => {
      const action = document.querySelector('.session-pin-action');
      const item = action?.closest('[data-sidebar="menu-item"]');
      if (!action || !item) return null;
      const actionRect = action.getBoundingClientRect();
      const itemRect = item.getBoundingClientRect();
      return {
        row: { x: itemRect.x + 12, y: itemRect.y + itemRect.height / 2 },
        action: { x: actionRect.x + actionRect.width / 2, y: actionRect.y + actionRect.height / 2 },
      };
    })()` ) as { row: { x: number; y: number }; action: { x: number; y: number } } | null;
    if (pinnedTarget) {
      window.webContents.sendInputEvent({ type: "mouseMove", x: 1_200, y: 72 });
      await new Promise((done) => setTimeout(done, 180));
    }
    const pinnedDefaultOpacity = pinnedTarget
      ? await window.webContents.executeJavaScript(`getComputedStyle(document.querySelector('.session-pin-action')).opacity`) as string
      : "";
    if (pinnedTarget) {
      window.webContents.sendInputEvent({ type: "mouseMove", x: Math.round(pinnedTarget.row.x), y: Math.round(pinnedTarget.row.y) });
      await new Promise((done) => setTimeout(done, 180));
    }
    const pinnedRowStyle = pinnedTarget
      ? await window.webContents.executeJavaScript(`(() => { const style = getComputedStyle(document.querySelector('.session-pin-action')); return { opacity: style.opacity, color: style.color }; })()`) as { opacity: string; color: string }
      : undefined;
    if (pinnedTarget) {
      window.webContents.sendInputEvent({ type: "mouseMove", x: Math.round(pinnedTarget.action.x), y: Math.round(pinnedTarget.action.y) });
      await new Promise((done) => setTimeout(done, 180));
    }
    const pinnedActionStyle = pinnedTarget
      ? await window.webContents.executeJavaScript(`(() => { const style = getComputedStyle(document.querySelector('.session-pin-action')); return { opacity: style.opacity, color: style.color }; })()`) as { opacity: string; color: string }
      : undefined;
    const pinnedHover = {
      skipped: !pinnedTarget,
      defaultOpacity: pinnedDefaultOpacity,
      rowOpacity: pinnedRowStyle?.opacity ?? "",
      rowColor: pinnedRowStyle?.color ?? "",
      actionOpacity: pinnedActionStyle?.opacity ?? "",
      actionColor: pinnedActionStyle?.color ?? "",
    };
    if (!pinnedHover.skipped && (Number(pinnedHover.defaultOpacity) < 0.99 || Number(pinnedHover.rowOpacity) < 0.99 || Number(pinnedHover.actionOpacity) < 0.99)) {
      throw new Error(`pinned session hover interaction failed: ${JSON.stringify(pinnedHover)}`);
    }
    process.stdout.write(`Prospero pinned session hover: ${JSON.stringify(pinnedHover)}\n`);
    const daemonRect = await window.webContents.executeJavaScript(`(() => {
      const daemon = document.querySelector('[data-testid="sidebar-daemon"]');
      if (!daemon) return null;
      const rect = daemon.getBoundingClientRect();
      return { x: rect.x + rect.width / 2, y: rect.y + rect.height / 2 };
    })()` ) as { x: number; y: number } | null;
    if (daemonRect) {
      window.webContents.sendInputEvent({ type: "mouseMove", x: Math.round(daemonRect.x), y: Math.round(daemonRect.y) });
      await new Promise((done) => setTimeout(done, 420));
    }
    const daemonInteraction = await window.webContents.executeJavaScript(`(async () => {
      const wait = (ms) => new Promise((done) => setTimeout(done, ms));
      const daemon = document.querySelector('[data-testid="sidebar-daemon"]');
      if (!daemon) return { trigger: false, card: false, settings: false, healthyRoot: false };
      const card = Boolean(document.querySelector('[data-slot="hover-card-content"]'));
      const settings = Array.from(document.querySelectorAll('[data-sidebar="menu-button"]'))
        .find((button) => button.textContent?.includes('设置') || button.textContent?.includes('Settings'));
      settings?.click();
      const started = Date.now();
      while (!document.querySelector('.settings-shell')) {
        if (Date.now() - started > 5_000) break;
        await wait(100);
      }
      const root = document.querySelector('#root');
      return {
        trigger: true,
        card,
        settings: Boolean(document.querySelector('.settings-shell')),
        healthyRoot: Boolean(root && root.childElementCount > 0),
      };
    })()` ) as { trigger: boolean; card: boolean; settings: boolean; healthyRoot: boolean };
    if (!daemonInteraction.trigger || !daemonInteraction.card || !daemonInteraction.settings || !daemonInteraction.healthyRoot) {
      throw new Error(`daemon sidebar interaction failed: ${JSON.stringify(daemonInteraction)}`);
    }
    process.stdout.write(`Prospero daemon interaction: ${JSON.stringify(daemonInteraction)}\n`);
  }
  if (smoke) {
    process.stdout.write("Prospero desktop smoke test passed\n");
    quitState = "tearing_down";
    tray?.destroy();
    tray = undefined;
    window.destroy();
    app.quit();
  }
}

function installIpc(): void {
  const projectTools = new ProjectTools(() => {
    const snapshot = store.snapshot();
    return [...snapshot.projects, ...snapshot.daemon.sessions.map(session => session.cwd)];
  }, absolutePath => shell.trashItem(absolutePath), runtime instanceof RustRuntime ? runtime : undefined);
  const projectHandlers = {
    "project-tools:list": projectTools.list.bind(projectTools),
    "project-tools:all-files": projectTools.listAllFiles.bind(projectTools),
    "project-tools:read": projectTools.read.bind(projectTools),
    "project-tools:file": projectTools.mutateFile.bind(projectTools),
    "project-tools:search": projectTools.search.bind(projectTools),
    "project-tools:cancel-search": projectTools.cancelSearch.bind(projectTools),
    "project-tools:status": projectTools.gitStatus.bind(projectTools),
    "project-tools:diff": projectTools.diff.bind(projectTools),
    "project-tools:diff-contents": projectTools.diffContents.bind(projectTools),
    "project-tools:history": projectTools.history.bind(projectTools),
    "project-tools:git": projectTools.mutateGit.bind(projectTools),
  };
  for (const [channel, handler] of Object.entries(projectHandlers)) {
    ipcMain.handle(channel, (event, ...args: unknown[]) => {
      if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
      return (handler as (...args: unknown[]) => unknown)(...args);
    });
  }
  const browserHandlers: Record<string, (...args: any[]) => unknown> = {
    "browser:state": () => browserManager.getState(),
    "browser:bounds": (bounds) => browserManager.setBounds(bounds),
    "browser:new-tab": (url) => browserManager.newTab(typeof url === "string" ? url : undefined),
    "browser:select-tab": (tabId) => browserManager.selectTab(requireId(tabId, "标签页")),
    "browser:close-tab": (tabId) => browserManager.closeTab(requireId(tabId, "标签页")),
    "browser:navigate": (url, tabId) => browserManager.navigate(requireSelection(url, "URL", 8192), typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:back": (tabId) => browserManager.back(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:forward": (tabId) => browserManager.forward(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:reload": (tabId) => browserManager.reload(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:stop": (tabId) => browserManager.stop(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:dev-mode": (enabled) => browserManager.setDevMode(Boolean(enabled)),
    "browser:devtools": (tabId) => browserManager.toggleDevTools(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:console": (tabId) => browserManager.getConsole(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:network": (tabId) => browserManager.getNetwork(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:clear-telemetry": (tabId) => browserManager.clearTelemetry(typeof tabId === "string" ? requireId(tabId, "标签页") : undefined),
    "browser:resolve-approval": (id, decision) => {
      if (decision !== "allow_once" && decision !== "allow_host" && decision !== "deny") throw new Error("授权决定无效");
      return browserManager.resolveApproval(requireId(id, "授权请求"), decision);
    },
    "browser:resolve-handoff": (id, note) => browserManager.resolveHumanTakeover(requireId(id, "人工接管"), typeof note === "string" ? note : undefined),
  };
  for (const [channel, handler] of Object.entries(browserHandlers)) {
    ipcMain.handle(channel, (event, ...args: unknown[]) => {
      if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
      return handler(...args);
    });
  }
  ipcMain.handle("window:menu", (event, raw: unknown) => {
    const window = BrowserWindow.fromWebContents(event.sender);
    if (!window || window !== mainWindow || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口");
    const request = windowMenuRequest(raw);
    const zoom = event.sender.getZoomFactor();
    return popupWindowMenu(window, { ...request, x: Math.round(request.x * zoom), y: Math.round(request.y * zoom) });
  });
  ipcMain.handle("appearance:get", () => windowAppearance(process.platform, nativeTheme));
  ipcMain.handle("snapshot:get", () => store.snapshot());
  ipcMain.handle("remote-host:list", () => remoteHostStore.list());
  ipcMain.handle("remote-host:import", (_event, raw: unknown) => {
    if (typeof raw !== "string" || raw.trim().length === 0 || raw.length > 65_536) throw new Error("配对二维码内容无效");
    const host = remoteHostStore.importPairing(raw);
    remoteShellManager.disconnect(host.id);
    return host;
  });
  ipcMain.handle("remote-host:remove", (_event, raw: unknown) => {
    if (typeof raw !== "string" || !SAFE_ID.test(raw)) throw new Error("远程主机 ID 无效");
    remoteShellManager.disconnect(raw);
    const removed = remoteHostStore.remove(raw);
    if (removed) { remoteWorkspaces.store.removeHost(raw); publishRemoteWorkspaces(); }
    return { ok: removed };
  });
  ipcMain.handle("remote-workspace:list", () => remoteWorkspaces.list());
  ipcMain.handle("remote-workspace:directories", (_event, raw: unknown) => remoteWorkspaces.directories(remoteDirectoryRequest(raw)));
  ipcMain.handle("remote-workspace:add", async (_event, raw: unknown) => {
    const input = requireObject(raw);
    const request = remoteDirectoryRequest(input);
    const name = input["name"] === undefined ? undefined : requireSelection(input["name"], "远程工作区名称", 80);
    const result = await remoteWorkspaces.add({ ...request, ...(name ? { name } : {}) });
    publishRemoteWorkspaces();
    return result;
  });
  ipcMain.handle("remote-workspace:forget", (_event, raw: unknown) => {
    const ok = remoteWorkspaces.store.remove(requireId(raw, "远程工作区"));
    publishRemoteWorkspaces();
    return { ok };
  });
  ipcMain.handle("remote-workspace:rename", (_event, raw: unknown, rawName: unknown) => {
    const result = remoteWorkspaces.store.rename(requireId(raw, "远程工作区"), requireSelection(rawName, "远程工作区名称", 80));
    publishRemoteWorkspaces();
    return result;
  });
  ipcMain.handle("remote-workspace:shells", (_event, raw: unknown) => remoteWorkspaces.listShells(requireId(raw, "远程工作区")));
  ipcMain.handle("remote-workspace:open", async (_event, raw: unknown, rawOptions: unknown) => {
    const options = rawOptions === undefined ? {} : requireObject(rawOptions);
    if (options["newSession"] !== undefined && typeof options["newSession"] !== "boolean") throw new Error("远程会话选项无效");
    const result = await remoteWorkspaces.open(requireId(raw, "远程工作区"), { ...(options["newSession"] === true ? { newSession: true } : {}) });
    publishRemoteWorkspaces();
    return result;
  });
  ipcMain.handle("remote-shell:connect", (_event, raw: unknown) => remoteShellManager.connect(requireId(raw, "远程主机")));
  ipcMain.handle("remote-shell:list", (_event, raw: unknown) => remoteShellManager.listShells(requireId(raw, "远程主机")));
  ipcMain.handle("remote-shell:attach", (_event, host: unknown, sid: unknown, owner: unknown) => remoteShellManager.attach(requireId(host, "远程主机"), requireId(sid, "远程会话"), owner === undefined ? undefined : requireId(owner, "终端视图")));
  ipcMain.handle("remote-shell:detach", (_event, host: unknown, sid: unknown, owner: unknown) => remoteShellManager.detach(requireId(host, "远程主机"), requireId(sid, "远程会话"), owner === undefined ? undefined : requireId(owner, "终端视图")));
  ipcMain.handle("remote-shell:create", (_event, rawHost: unknown, rawCwd: unknown) => {
    const cwd = rawCwd === undefined ? undefined : typeof rawCwd === "string" && rawCwd.length <= 4096 ? rawCwd : (() => { throw new Error("远程工作目录无效"); })();
    return remoteShellManager.createShell(requireId(rawHost, "远程主机"), cwd);
  });
  ipcMain.handle("remote-shell:input", (_event, rawHost: unknown, rawSid: unknown, rawData: unknown, owner: unknown) => {
    if (typeof rawSid !== "string" || !SAFE_ID.test(rawSid) || typeof rawData !== "string" || rawData.length > 350_000 || !/^[A-Za-z0-9+/]*={0,2}$/.test(rawData)) throw new Error("远程终端输入无效或粘贴内容过大");
    return remoteShellManager.input(requireId(rawHost, "远程主机"), rawSid, rawData, owner === undefined ? undefined : requireId(owner, "终端视图"));
  });
  ipcMain.handle("remote-shell:resize", (_event, rawHost: unknown, rawSid: unknown, rawCols: unknown, rawRows: unknown, owner: unknown) => {
    if (typeof rawSid !== "string" || !SAFE_ID.test(rawSid) || typeof rawCols !== "number" || !Number.isInteger(rawCols) || rawCols < 2 || rawCols > 500 || typeof rawRows !== "number" || !Number.isInteger(rawRows) || rawRows < 2 || rawRows > 300) throw new Error("远程终端尺寸无效");
    return remoteShellManager.resize(requireId(rawHost, "远程主机"), rawSid, rawCols, rawRows, owner === undefined ? undefined : requireId(owner, "终端视图"));
  });
  ipcMain.handle("remote-shell:kill", (_event, rawHost: unknown, rawSid: unknown) => {
    if (typeof rawSid !== "string") throw new Error("远程会话无效");
    return remoteShellManager.kill(requireId(rawHost, "远程主机"), rawSid);
  });
  ipcMain.handle("remote-shell:disconnect", (_event, raw: unknown) => remoteShellManager.disconnect(requireId(raw, "远程主机")));
  ipcMain.handle("daemon:start", () => runtime.start());
  ipcMain.handle("daemon:stop", () => runtime.stop());
  ipcMain.handle("daemon:restart", () => runtime.restart());
  ipcMain.handle("project:choose", async () => {
    const result = await dialog.showOpenDialog(mainWindow!, { title: "添加项目", properties: ["openDirectory"] });
    if (result.canceled || !result.filePaths[0]) return null;
    store.rememberProject(result.filePaths[0]);
    return result.filePaths[0];
  });
  ipcMain.handle("project:forget", (_event, path: unknown) => {
    if (typeof path !== "string") throw new Error("路径无效");
    return store.forgetProject(path);
  });
  ipcMain.handle("project:rename", (_event, path: unknown, name: unknown) => {
    if (typeof path !== "string" || typeof name !== "string") throw new Error("工作区名称无效");
    return store.renameProject(path, name);
  });
  ipcMain.handle("project:pin", (_event, path: unknown, pinned: unknown) => {
    if (typeof path !== "string" || typeof pinned !== "boolean") throw new Error("工作区置顶状态无效");
    return store.setProjectPinned(path, pinned);
  });
  ipcMain.handle("session:rename", (_event, rawId: unknown, rawTitle: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (typeof rawTitle !== "string") throw new Error("会话名称无效");
    if (runtime instanceof RustRuntime) return runtime.rename(sessionId, rawTitle);
    return store.renameSession(sessionId, rawTitle);
  });
  ipcMain.handle("session:archive", (_event, rawId: unknown, archived: unknown, nativeId: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (typeof archived !== "boolean") throw new Error("归档状态无效");
    if (nativeId !== undefined && (typeof nativeId !== "string" || nativeId.length > 256)) throw new Error("原生对话 ID 无效");
    if (runtime instanceof RustRuntime) return runtime.setSessionArchived(sessionId, archived, nativeId as string | undefined);
    throw new Error("请更新电脑端以归档并释放会话");
  });
  ipcMain.handle("session:native-candidates", (_event, rawId: unknown, query: unknown) => {
    const id = requireId(rawId, "会话");
    if (typeof query !== "string" || query.length > 300) throw new Error("查询无效");
    if (runtime instanceof RustRuntime) return runtime.nativeConversationCandidates(id, query);
    throw new Error("请更新电脑端以绑定原生对话");
  });
  ipcMain.handle("session:pin", (_event, rawId: unknown, pinned: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (typeof pinned !== "boolean") throw new Error("置顶状态无效");
    return store.setSessionPinned(sessionId, pinned);
  });
  ipcMain.handle("workspace:tabs:set", async (_event, raw: unknown) => {
    const input = requireObject(raw);
    const workspace = typeof input["workspace"] === "string" ? input["workspace"].trim() : "";
    if (!workspace || workspace.length > 4096) throw new Error("工作区路径无效");
    const openSessionIds = Array.isArray(input["openSessionIds"])
      ? input["openSessionIds"].filter((id): id is string => typeof id === "string" && id.length > 0 && id.length <= 200).slice(0, 64)
      : [];
    const activeSessionId = typeof input["activeSessionId"] === "string" && input["activeSessionId"] ? requireId(input["activeSessionId"], "活动会话") : undefined;
    const splitSessionId = typeof input["splitSessionId"] === "string" && input["splitSessionId"] ? requireId(input["splitSessionId"], "分屏会话") : undefined;
    if (runtime instanceof RustRuntime) {
      return runtime.setWorkspaceTabs({
        workspace,
        openSessionIds,
        ...(activeSessionId ? { activeSessionId } : {}),
        ...(splitSessionId ? { splitSessionId } : {}),
      });
    }
    return store.snapshot();
  });
  ipcMain.handle("session:unread", (_event, rawId: unknown, unread: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (typeof unread !== "boolean") throw new Error("会话未读状态无效");
    return store.setSessionUnread(sessionId, unread);
  });
  ipcMain.handle("session:missing", (_event, rawId: unknown) => {
    return store.forgetMissingSession(requireId(rawId, "会话"));
  });
  ipcMain.handle("skills:list", async (_event, rawCwd: unknown) => {
    if (typeof rawCwd !== "string") throw new Error("工作区路径无效");
    const cwd = resolve(rawCwd);
    if (!store.snapshot().projects.some((project) => project.toLocaleLowerCase() === cwd.toLocaleLowerCase())) throw new Error("只能查看已添加工作区的 Skills");
    const result = await runtime.request(`/_prospero/control/skills?cwd=${encodeURIComponent(cwd)}`);
    return Array.isArray(result?.["items"]) ? result["items"] : [];
  });
  ipcMain.handle("skills:reveal", async (_event, rawPath: unknown, rawCwd: unknown) => {
    if (typeof rawPath !== "string" || typeof rawCwd !== "string" || !isAbsolute(rawPath)) throw new Error("Skill 路径无效");
    const cwd = resolve(rawCwd);
    if (!store.snapshot().projects.some((project) => project.toLocaleLowerCase() === cwd.toLocaleLowerCase())) throw new Error("工作区路径无效");
    const result = await runtime.request(`/_prospero/control/skills?cwd=${encodeURIComponent(cwd)}`);
    const items = Array.isArray(result?.["items"]) ? result["items"] : [];
    if (!items.some((item) => item && typeof item === "object" && String((item as JsonObject)["path"]) === rawPath)) throw new Error("Skill 不属于当前工作区的有效目录");
    shell.showItemInFolder(rawPath);
    return { ok: true };
  });
  ipcMain.handle("workflow-template:save", (_event, raw: unknown) => {
    return store.saveWorkflowTemplate(requireObject(raw) as unknown as WorkflowTemplate);
  });
  ipcMain.handle("workflow-template:delete", (_event, rawId: unknown) => {
    return store.deleteWorkflowTemplate(requireId(rawId, "模板"));
  });
  // 剪贴板走主进程,不用网页的 Clipboard API。后者在这里注定失败:渲染进程的权限
  // 被一律拒绝(见下面的 setPermissionRequestHandler / setPermissionCheckHandler),
  // readText 拿不到 clipboard-read、writeText 拿不到 clipboard-sanitized-write。
  // 顺带修好 OSC 52 —— tmux copy-mode 里 yank、vim 里 "+y 本该同步到系统剪贴板。
  ipcMain.handle("external:open", async (_event, value: unknown) => {
    const url = normalizeExternalUrl(value);
    if (!url) throw new Error("链接无效");
    await shell.openExternal(url);
    return { ok: true };
  });
  ipcMain.handle("clipboard:read", () => clipboard.readText());
  ipcMain.handle("terminal:clipboard-image", (event, rawId: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    const id = requireId(rawId, "终端会话");
    const session = store.snapshot().daemon.sessions.find(item => item.id === id);
    if (!session || session.kind !== "pty" || !supportsTerminalImagePaste(session.agent)) throw new Error("此会话不支持图片粘贴 / Image paste is unavailable for this session");
    const copiedFiles = readClipboardFilePaths();
    if (copiedFiles.length > 0) {
      return { path: copiedFiles[0]! };
    }
    const image = clipboard.readImage();
    if (image.isEmpty()) throw new Error("剪贴板中没有图片 / No image in clipboard");
    const bytes = image.toPNG();
    if (bytes.length > 20 * 1024 * 1024) throw new Error("图片不能超过 20 MB / Image exceeds 20 MB");
    const directory = resolve(app.getPath("userData"), "terminal-attachments", id);
    mkdirSync(directory, { recursive: true, mode: 0o700 });
    const path = resolve(directory, `${randomUUID()}.png`);
    writeFileSync(path, bytes, { mode: 0o600, flag: "wx" });
    return { path };
  });
  ipcMain.handle("terminal:context-menu", (event, raw: unknown) => {
    const options = requireObject(raw);
    if (typeof options["copy"] !== "boolean" || typeof options["paste"] !== "boolean") throw new Error("终端菜单参数无效");
    const owner = BrowserWindow.fromWebContents(event.sender);
    if (!owner || owner.isDestroyed()) return;
    Menu.buildFromTemplate([{ role: "copy", enabled: options["copy"] }, { role: "paste", enabled: options["paste"] }]).popup({ window: owner });
  });
  ipcMain.handle("terminal:stream:open", async (event, rawSessionId: unknown, rawRequestId: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    const sessionId = requireId(rawSessionId, "终端会话");
    const requestId = requireId(rawRequestId, "终端流请求");
    // Older daemons retain the HTTP terminal view path.  This explicit health
    // feature check prevents a missing route from being presented as a live stream.
    if (!RUST_BACKEND) return { supported: false };
    if (!(runtime instanceof RustRuntime)) throw new Error("Rust 服务尚未就绪，无法检查终端流功能");
    if (!(await runtime.supportsTerminalStream(sessionId))) return { supported: false };
    await terminalStreamBridge.open(event.sender, sessionId, requestId);
    return { supported: true };
  });
  ipcMain.handle("native-terminal:available", (event) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (process.env["PROSPERO_NATIVE_GHOSTTY"] === "0") return { available: false, reason: "Native Ghostty is disabled" };
    if (!RUST_BACKEND) return { available: false, reason: "Native terminals require the Rust daemon backend" };
    return nativeGhosttyManager.availability();
  });
  ipcMain.handle("native-terminal:open", async (event, rawSessionId: unknown, rawFontSize: unknown, rawFontFamily: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (process.env["PROSPERO_NATIVE_GHOSTTY"] === "0") throw new Error("Native Ghostty is disabled");
    if (!RUST_BACKEND || !(runtime instanceof RustRuntime)) throw new Error("Native terminals require the Rust daemon backend");
    const sessionId = requireId(rawSessionId, "终端会话");
    const fontSize = rawFontSize === undefined ? 13 : rawFontSize;
    if (typeof fontSize !== "number" || !Number.isFinite(fontSize)) throw new Error("Invalid native terminal font size");
    if (rawFontFamily !== undefined && (typeof rawFontFamily !== "string" || Buffer.byteLength(rawFontFamily, "utf8") > 200 || /[\u0000-\u001f\u007f]/.test(rawFontFamily))) throw new Error("Invalid native terminal font family");
    const window = BrowserWindow.fromWebContents(event.sender);
    if (!window || window !== mainWindow || window.isDestroyed()) throw new Error("无效的窗口 / Invalid window");
    const id = await nativeGhosttyManager.open(window, event.sender.id, sessionId, fontSize, rawFontFamily as string | undefined);
    return { id };
  });
  ipcMain.handle("native-terminal:update", (event, rawId: unknown, rawBounds: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (typeof rawId !== "number" || !Number.isSafeInteger(rawId)) throw new Error("Native terminal id is invalid");
    const value = requireObject(rawBounds);
    const bounds = {
      x: value["x"], y: value["y"], width: value["width"], height: value["height"],
      visible: value["visible"],
      ...(value["focus"] === undefined ? {} : { focus: value["focus"] }),
      ...(value["preserveGrid"] === undefined ? {} : { preserveGrid: value["preserveGrid"] }),
    };
    if (
      ![bounds.x, bounds.y, bounds.width, bounds.height].every(item => typeof item === "number" && Number.isFinite(item))
      || typeof bounds.visible !== "boolean"
      || (bounds.focus !== undefined && typeof bounds.focus !== "boolean")
      || (bounds.preserveGrid !== undefined && typeof bounds.preserveGrid !== "boolean")
    ) throw new Error("Native terminal bounds are invalid");
    // DOM rectangles are CSS pixels; AppKit frames use unzoomed window points.
    const zoom = event.sender.getZoomFactor();
    nativeGhosttyManager.update(rawId, {
      ...(bounds as { x: number; y: number; width: number; height: number; visible: boolean; focus?: boolean; preserveGrid?: boolean }),
      x: (bounds.x as number) * zoom, y: (bounds.y as number) * zoom,
      width: (bounds.width as number) * zoom, height: (bounds.height as number) * zoom,
    });
    return { ok: true };
  });
  ipcMain.handle("native-terminal:close", (event, rawId: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (typeof rawId !== "number" || !Number.isSafeInteger(rawId)) throw new Error("Native terminal id is invalid");
    nativeGhosttyManager.close(rawId);
    return { ok: true };
  });
  ipcMain.handle("native-terminal:action", async (event, rawId: unknown, rawAction: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (typeof rawId !== "number" || !Number.isSafeInteger(rawId)) throw new Error("Native terminal id is invalid");
    if (rawAction !== "acquire" && rawAction !== "takeover" && rawAction !== "release") throw new Error("Native terminal action is invalid");
    await nativeGhosttyManager.action(rawId, rawAction);
    return { ok: true };
  });
  ipcMain.handle("native-terminal:search", (event, rawId: unknown, rawText: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (typeof rawId !== "number" || !Number.isSafeInteger(rawId)) throw new Error("Native terminal id is invalid");
    if (typeof rawText !== "string" || Buffer.byteLength(rawText, "utf8") > 4096 || rawText.includes("\0")) throw new Error("Native terminal search text is invalid");
    nativeGhosttyManager.search(rawId, rawText);
    return { ok: true };
  });
  ipcMain.handle("native-terminal:search-step", (event, rawId: unknown, rawStep: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (typeof rawId !== "number" || !Number.isSafeInteger(rawId)) throw new Error("Native terminal id is invalid");
    if (rawStep !== "next" && rawStep !== "previous" && rawStep !== "end") throw new Error("Native terminal search step is invalid");
    nativeGhosttyManager.searchStep(rawId, rawStep);
    return { ok: true };
  });
  ipcMain.handle("native-terminal:input-text", (event, rawId: unknown, rawText: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) throw new Error("无效的窗口 / Invalid window");
    if (typeof rawId !== "number" || !Number.isSafeInteger(rawId)) throw new Error("Native terminal id is invalid");
    if (typeof rawText !== "string" || Buffer.byteLength(rawText, "utf8") > 8192 || rawText.includes("\0")) throw new Error("Native terminal input is invalid");
    nativeGhosttyManager.inputText(rawId, rawText);
    return { ok: true };
  });
  ipcMain.handle("clipboard:write", (_event, value: unknown) => {
    if (typeof value !== "string") throw new Error("剪贴板内容无效");
    // 终端可能选中极长的输出,截断避免把几百 MB 塞进系统剪贴板。
    clipboard.writeText(value.slice(0, 4_000_000));
    return { ok: true };
  });
  ipcMain.handle("network:interfaces", () => {
    // 监听地址要能选具体网卡:手机走 LAN 直连时,绑到某一张网卡比 0.0.0.0
    // 更容易排查(尤其同时挂着 WireGuard 之类的虚拟网卡时)。
    const interfaces = networkInterfaces();
    const candidates: Array<{ label: string; address: string }> = [];
    for (const [name, entries] of Object.entries(interfaces)) {
      for (const entry of entries ?? []) {
        if (entry.family !== "IPv4" || entry.internal) continue;
        candidates.push({ label: `${name} · ${entry.address}`, address: entry.address });
      }
    }
    return candidates;
  });
  ipcMain.handle("path:reveal", async (_event, path: unknown) => {
    if (typeof path !== "string" || !isAbsolute(path) || !existsSync(path) || !store.isKnownPath(path)) return { ok: false, error: "路径不属于当前项目、会话或 worktree" };
    shell.showItemInFolder(path);
    return { ok: true };
  });
  ipcMain.handle("path:terminal", async (_event, path: unknown) => {
    if (typeof path !== "string" || !isAbsolute(path) || !existsSync(path) || !store.isKnownPath(path)) return { ok: false, error: "路径不属于当前工作区" };
    if (process.platform === "darwin") {
      // `open -a Terminal <dir>` 走 LaunchServices,不需要知道终端装在哪,
      // 用户把默认终端换成 iTerm 之类也不影响这条路径。
      return await new Promise<{ ok: boolean; error?: string }>((complete) => {
        const child = spawn("/usr/bin/open", ["-a", "Terminal", path], { cwd: path, detached: true, stdio: "ignore" });
        child.once("error", (error) => complete({ ok: false, error: error.message }));
        child.once("spawn", () => { child.unref(); complete({ ok: true }); });
      });
    }
    const alias = process.env["LOCALAPPDATA"]
      ? resolve(process.env["LOCALAPPDATA"], "Microsoft", "WindowsApps", "wt.exe")
      : undefined;
    const candidates = [...new Set([alias, "wt.exe"].filter((candidate): candidate is string => Boolean(candidate)))];
    let lastError = "未找到 Windows Terminal";
    for (const executable of candidates) {
      if (isAbsolute(executable) && !existsSync(executable)) continue;
      const result = await new Promise<{ ok: boolean; error?: string }>((complete) => {
        const child = spawn(executable, ["-d", path], { cwd: path, detached: true, windowsHide: false, stdio: "ignore" });
        child.once("error", (error) => complete({ ok: false, error: error.message }));
        child.once("spawn", () => { child.unref(); complete({ ok: true }); });
      });
      if (result.ok) return result;
      lastError = result.error ?? lastError;
    }
    return { ok: false, error: `无法打开 Windows Terminal：${lastError}。请从 Microsoft Store 安装或修复 Windows Terminal。` };
  });
  ipcMain.handle("sessions:list", async (_event, rawRequest: unknown) => {
    const request = sessionPageRequest(rawRequest);
    if (runtime instanceof RustRuntime) {
      const page = request.requestId
        ? await sessionPageRequests.run(`${_event.sender.id}:${request.requestId}`, signal => runtime.listSessions(request, signal))
        : await runtime.listSessions(request);
      store.hydrateSessions(page.items);
      return page;
    }
    const params = new URLSearchParams();
    if (request.cursor) params.set("cursor", request.cursor);
    if (request.limit !== undefined) params.set("limit", String(request.limit));
    if (request.query) params.set("query", request.query);
    // The daemon's default is the complete population. Omit `false` so older
    // daemons that only recognize `terminal=true` remain compatible.
    if (request.terminal === true) params.set("terminal", "true");
    for (const id of request.ids ?? []) params.append("id", id);
    const page = sessionPageFromControl(
      await runtime.request(`/_prospero/control/sessions${params.size ? `?${params}` : ""}`),
      (sessionId) => store.sessionTitle(sessionId),
    );
    store.hydrateSessions(page.items);
    return page;
  });
  ipcMain.handle("sessions:cancel", (_event, rawId: unknown) => sessionPageRequests.cancel(`${_event.sender.id}:${requireId(rawId, "分页请求")}`));
  ipcMain.handle("timeline:read", (event, rawId: unknown, rawQuery: unknown, rawRequest: unknown) => {
    if (!(runtime instanceof RustRuntime)) throw new Error("当前后端不支持时间线分页");
    const id = requireId(rawId, "会话"); const query = requireObject(rawQuery);
    return sessionPageRequests.run(`${event.sender.id}:${requireId(rawRequest, "请求")}`, signal => runtime.readTimeline(id, { before: optionalCursor(query["before"]), after: optionalCursor(query["after"]), limit: optionalCursor(query["limit"], 100) }, signal));
  });
  ipcMain.handle("timeline:changes", (event, rawId: unknown, after: unknown, rawRequest: unknown) => {
    if (!(runtime instanceof RustRuntime)) throw new Error("当前后端不支持时间线分页");
    const id = requireId(rawId, "会话"); const cursor = optionalCursor(after) ?? 0;
    return sessionPageRequests.run(
      `${event.sender.id}:${requireId(rawRequest, "请求")}`,
      signal => runtime.readTimelineChanges(id, cursor, signal),
      TIMELINE_LONG_POLL_WAIT_MS + 10_000,
    );
  });
  ipcMain.handle("timeline:lookup", (event, rawId: unknown, rawIds: unknown, rawRequest: unknown) => {
    if (!(runtime instanceof RustRuntime)) throw new Error("当前后端不支持时间线分页");
    const id = requireId(rawId, "会话");
    if (!Array.isArray(rawIds) || rawIds.length > 40) throw new Error("时间线查询数量无效");
    const ids = rawIds.map(id => requireId(id, "记录"));
    return sessionPageRequests.run(`${event.sender.id}:${requireId(rawRequest, "请求")}`, signal => runtime.lookupTimeline(id, ids, signal));
  });
  ipcMain.handle("timeline:body", (event, rawId: unknown, rawRecord: unknown, rawQuery: unknown, rawRequest: unknown) => {
    if (!(runtime instanceof RustRuntime)) throw new Error("当前后端不支持正文分页");
    const id = requireId(rawId, "会话"); const record = requireId(rawRecord, "记录"); const query = requireObject(rawQuery);
    return sessionPageRequests.run(`${event.sender.id}:${requireId(rawRequest, "请求")}`, signal => runtime.readTimelineText(id, record, { part: optionalCursor(query["part"], 16384), generation: optionalCursor(query["generation"]) }, signal));
  });
  ipcMain.handle("session:create", async (_event, raw: unknown) => {
    const input = requireObject(raw) as SessionCreateInput;
    const normalized = resolve(String(input.cwd ?? ""));
    if (!isSessionLaunchWorkspace(store.snapshot(), normalized)) {
      if (!input.sourceSessionId) throw new Error("只能在已添加的项目或可用 worktree 中创建会话");
      const sourceId = requireId(input.sourceSessionId, "原会话");
      const page = runtime instanceof RustRuntime
        ? await runtime.listSessions({ ids: [sourceId], limit: 1 })
        : await runtime.request(`/_prospero/control/sessions?id=${encodeURIComponent(sourceId)}&limit=1`);
      const source = Array.isArray(page?.items) ? page.items.map(sessionInfoFromControl).find(session => session.id === sourceId) : undefined;
      if (!source || resolve(source.cwd) !== normalized) throw new Error("原会话的工作目录不可用，请重新选择工作区 / Original session workspace is unavailable");
    }
    if (!existsSync(normalized) || !statSync(normalized).isDirectory()) throw new Error("原工作目录已不可用，请选择有效的工作区 / Workspace directory is unavailable");
    if (!["codex", "claude", "deepseek", "opencode", "pi", "agy", "grok", "trae", "shell", "custom"].includes(input.agent)) throw new Error("Agent 无效");
    if (input.kind !== "structured" && input.kind !== "pty") throw new Error("会话类型无效");
    if (!["strict", "standard", "yolo"].includes(input.approvalPolicy)) throw new Error("审批策略无效");
    if (input.command) {
      const confirmation = await dialog.showMessageBox(mainWindow!, {
        type: "warning", title: "运行自定义终端命令", message: "这个会话将运行自定义命令",
        detail: String(input.command).slice(0, 2_000), buttons: ["取消", "运行"], defaultId: 0, cancelId: 0,
      });
      if (confirmation.response !== 1) throw new Error("已取消运行自定义命令");
    }
    const created = sessionInfoFromControl(await runtime.request("/_prospero/control/session/create", {
      method: "POST",
      timeoutMs: 180_000,
      body: {
        cwd: normalized,
        agent: input.agent,
        kind: input.kind,
        approvalPolicy: input.approvalPolicy,
        ...(input.mode ? { mode: input.mode } : {}),
        ...(input.model ? { model: requireSelection(input.model, "模型", 300) } : {}),
        ...(input.effort ? { effort: requireSelection(input.effort, "推理强度", 80) } : {}),
        ...(input.agentPreset ? { agentPreset: requireSelection(input.agentPreset, "Agent 预设", 300) } : {}),
        ...(input.command ? { command: String(input.command).slice(0, 2_000) } : {}),
        ...(input.resume ? { resume: input.resume } : {}),
        ...(input.accountId ? { accountId: requireId(input.accountId, "账号") } : {}),
        cols: Math.max(20, Math.min(500, Number(input.cols) || 120)),
        rows: Math.max(5, Math.min(300, Number(input.rows) || 40)),
      },
    }));
    store.hydrateSessions([created]);
    return created;
  });
  ipcMain.handle("session:view", async (event, rawId: unknown, rawQuery: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const query = rawQuery === undefined ? {} : requireObject(rawQuery);
    const params = new URLSearchParams();
    for (const key of ["knownSeq", "afterSeq", "outputAfterSeq", "waitMs"]) {
      const value = query[key];
      if (value !== undefined) {
        if (!Number.isSafeInteger(value) || Number(value) < 0) throw new Error("游标无效");
        params.set(key, String(value));
      }
    }
    const key = `${String(event.sender.id)}:${sessionId}`;
    sessionViewControllers.get(key)?.abort();
    const controller = new AbortController();
    sessionViewControllers.set(key, controller);
    try {
      return await runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/view${params.size ? `?${params}` : ""}`, { signal: controller.signal });
    } catch (error) {
      if (controller.signal.aborted) return null;
      if (isMissingSessionError(error)) store.forgetMissingSession(sessionId);
      throw error;
    } finally {
      if (sessionViewControllers.get(key) === controller) sessionViewControllers.delete(key);
    }
  });
  ipcMain.handle("session:view:cancel", (event, rawId: unknown) => {
    const key = `${String(event.sender.id)}:${requireId(rawId, "会话")}`;
    sessionViewControllers.get(key)?.abort();
    sessionViewControllers.delete(key);
    return { ok: true };
  });
  ipcMain.handle("session:interact", (_event, rawId: unknown, rawMessage: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const message = requireObject(rawMessage);
    if (typeof message["type"] !== "string" || !INTERACTION_TYPES.has(message["type"])) throw new Error("不支持的会话操作");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/interact`, { method: "POST", body: message });
  });
  ipcMain.handle("session:fork", async (_event, rawId: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (!RUST_BACKEND) throw new Error("聊天分支需要 Rust daemon");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/fork`, { method: "POST", timeoutMs: 180_000 });
  });
  ipcMain.handle("session:interrupt", (_event, rawId: unknown) => runtime.request(`/_prospero/control/session/${encodeURIComponent(requireId(rawId, "会话"))}/interrupt`, { method: "POST" }));
  ipcMain.handle("session:kill", async (_event, rawId: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (!store.isKnownSession(sessionId)) throw new Error("会话不存在");
    const confirmation = await dialog.showMessageBox(mainWindow!, { type: "warning", title: "结束会话", message: RUST_BACKEND ? "结束这个会话？" : "结束并删除这个会话？", detail: RUST_BACKEND ? "终端进程将停止，历史记录会保留。" : "运行中的 Agent 将被终止。", buttons: ["取消", "结束会话"], defaultId: 0, cancelId: 0 });
    if (confirmation.response !== 1) return null;
    const result = await runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/kill`, { method: "POST" });
    store.forgetSessionTitle(sessionId);
    return result;
  });
  ipcMain.handle("session:tool-output", (_event, rawId: unknown, rawCallId: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const callId = requireId(rawCallId, "工具调用");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/tool-output?callId=${encodeURIComponent(callId)}`);
  });
  ipcMain.handle("session:subagent", (_event, rawId: unknown, rawSubagent: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const subagentId = requireId(rawSubagent, "子 Agent");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/subagent/${encodeURIComponent(subagentId)}/events`);
  });
  ipcMain.handle("session:cross-model-child", (_event, rawId: unknown, raw: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const input = requireObject(raw);
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/cross-model-children`, { method: "POST", body: input, timeoutMs: 180_000 });
  });
  ipcMain.handle("usage:get", (_event, rawId: unknown) => {
    const params = new URLSearchParams();
    if (rawId !== undefined) {
      const sessionId = requireId(rawId, "会话");
      if (!store.snapshot().daemon.sessions.some((session) => session.id === sessionId && session.kind === "structured")) throw new Error("结构化会话不存在");
      params.set("sid", sessionId);
    }
    return runtime.request(`/_prospero/control/usage${params.size ? `?${params}` : ""}`);
  });
  ipcMain.handle("session:suggestions", (_event, rawId: unknown, rawQuery: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (typeof rawQuery !== "string" || rawQuery.length > 200) throw new Error("Skill 查询无效");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/suggestions?kind=skill&query=${encodeURIComponent(rawQuery)}`)
      .then((result) => Array.isArray(result?.["items"]) ? result["items"] : []);
  });
  ipcMain.handle("session:modes", (_event, rawId: unknown) => {
    const sessionId = requireId(rawId, "会话");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/modes`);
  });
  ipcMain.handle("session:mode:set", (_event, rawId: unknown, rawMode: unknown) => {
    const sessionId = requireId(rawId, "会话");
    if (rawMode !== "default" && rawMode !== "plan") throw new Error("会话模式无效");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/modes`, { method: "POST", body: { mode: rawMode } });
  });
  ipcMain.handle("launch:models", (_event, rawAgent: unknown, rawAccountId: unknown) => {
    if (rawAgent !== "codex" && rawAgent !== "claude" && rawAgent !== "deepseek" && rawAgent !== "opencode" && rawAgent !== "pi" && rawAgent !== "agy") throw new Error("Agent 不支持模型目录");
    const params = new URLSearchParams({ agent: rawAgent });
    if (rawAccountId !== undefined) params.set("accountId", requireId(rawAccountId, "账号"));
    return runtime.request(`/_prospero/control/launch/models?${params}`);
  });
  ipcMain.handle("session:models", (_event, rawId: unknown) => {
    const sessionId = requireId(rawId, "会话");
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/models`);
  });
  ipcMain.handle("session:model:set", (_event, rawId: unknown, rawModel: unknown, rawEffort: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const model = requireSelection(rawModel, "模型", 300);
    const effort = rawEffort === undefined ? undefined : requireSelection(rawEffort, "推理强度", 80);
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/models`, {
      method: "POST",
      body: { model, ...(effort ? { effort } : {}) },
    });
  });
  ipcMain.handle("session:model-source:set", (_event, rawId: unknown, rawInput: unknown) => {
    const sessionId = requireId(rawId, "会话");
    const body = sessionModelSourceSwitchRequest(rawInput);
    return runtime.request(`/_prospero/control/session/${encodeURIComponent(sessionId)}/model-source`, {
      method: "POST",
      body,
    });
  });
  ipcMain.handle("orchestration:action", async (_event, rawMethod: unknown, rawParams: unknown) => {
    if (typeof rawMethod !== "string" || !ORCHESTRATION_METHODS.has(rawMethod)) throw new Error("不支持的编排操作");
    const params = requireObject(rawParams);
    const snapshot = store.snapshot();
    if ((rawMethod === "worker.start" || rawMethod === "automation.start") && (typeof params["cwd"] !== "string" || !snapshot.projects.some((path) => path.toLocaleLowerCase() === resolve(params["cwd"] as string).toLocaleLowerCase()))) throw new Error("编排只能从已添加的项目启动");
    if (["task.cancel", "task.retry", "worker.start", "worker.stop"].includes(rawMethod)) {
      if (typeof params["taskId"] !== "string" || !snapshot.orchestration.tasks.some((task) => task["id"] === params["taskId"])) throw new Error("任务不存在");
    }
    if (["run.complete", "run.abandon", "run.delete", "task.create", "automation.start", "automation.pause", "graph.apply"].includes(rawMethod)) {
      if (typeof params["runId"] !== "string" || !snapshot.orchestration.runs.some((run) => run["id"] === params["runId"])) throw new Error("Run 不存在");
    }
    if (rawMethod.startsWith("worktree.")) {
      if (typeof params["assetId"] !== "string" || !snapshot.orchestration.worktreeAssets.some((asset) => asset["id"] === params["assetId"])) throw new Error("worktree 资产不存在");
    }
    if ((rawMethod === "run.create" || rawMethod === "graph.create") && params["coordinatorSessionId"] !== undefined) {
      const coordinatorId = requireId(params["coordinatorSessionId"], "协调者会话");
      if (!snapshot.daemon.sessions.some((session) => session.id === coordinatorId && session.kind === "structured")) throw new Error("协调者会话不存在");
    }
    if (rawMethod === "run.delete" || rawMethod === "worktree.cleanup") {
      const confirmation = await dialog.showMessageBox(mainWindow!, { type: "warning", title: rawMethod === "run.delete" ? "删除 Run" : "清理 worktree", message: "确认执行这个不可逆操作？", detail: rawMethod === "worktree.cleanup" ? "仅已通过安全检查的 worktree 可以被清理；分支默认保留。" : "Run 历史将被删除。", buttons: ["取消", "确认"], defaultId: 0, cancelId: 0 });
      if (confirmation.response !== 1) return { cancelled: true };
    }
    return runtime.request("/_prospero/control/orchestration/action", {
      method: "POST",
      body: { method: rawMethod, params },
      timeoutMs: ["worker.start", "automation.start", "worktree.inspect", "worktree.cleanup"].includes(rawMethod) ? 180_000 : 60_000,
    });
  });
  ipcMain.handle("orchestration:task", async (_event, rawId: unknown) => {
    const taskId = requireId(rawId, "任务");
    if (!store.snapshot().orchestration.tasks.some((task) => task["id"] === taskId)) throw new Error("任务不存在");
    const task = await runtime.request(`/_prospero/control/orchestration/task/${encodeURIComponent(taskId)}`);
    if (!task) throw new Error("任务不存在");
    return task;
  });
  ipcMain.handle("orchestration:run-tasks", async (_event, rawId: unknown) => {
    const runId = requireId(rawId, "Run");
    if (!store.snapshot().orchestration.runs.some((run) => run["id"] === runId)) throw new Error("Run 不存在");
    const result = await runtime.request(`/_prospero/control/orchestration/run/${encodeURIComponent(runId)}/tasks`);
    if (!result || !Array.isArray(result["items"])) throw new Error("无法读取 Run 任务");
    return result["items"].map((item) => requireObject(item));
  });
  ipcMain.handle("orchestration:gate", (_event, rawId: unknown, rawDecision: unknown) => {
    const id = requireId(rawId, "Gate");
    if (!store.snapshot().orchestration.gates.some((gate) => gate["id"] === id)) throw new Error("Gate 不存在");
    if (typeof rawDecision !== "string" || !rawDecision.trim() || rawDecision.length > 20_000) throw new Error("决策无效");
    return runtime.request(`/_prospero/control/orchestration/gate/${encodeURIComponent(id)}/resolve`, { method: "POST", body: { decision: rawDecision.trim() } });
  });
  ipcMain.handle("orchestration:settle", (_event, rawDispatchId: unknown, rawSuccess: unknown, rawOutcome: unknown) => {
    const dispatchId = requireId(rawDispatchId, "派发");
    const dispatch = store.snapshot().orchestration.dispatches.find((candidate) => candidate["id"] === dispatchId);
    if (!dispatch) throw new Error("派发不存在");
    if (rawSuccess !== true && rawSuccess !== false) throw new Error("交付结果无效");
    if (typeof rawOutcome !== "string" || !rawOutcome.trim() || rawOutcome.length > 20_000) throw new Error("请填写交付摘要");
    return runtime.request(`/_prospero/control/orchestration/dispatch/${encodeURIComponent(dispatchId)}/settle`, { method: "POST", body: { success: rawSuccess, outcome: rawOutcome.trim() } });
  });
  ipcMain.handle("account:models", async (_event, raw: unknown) => {
    const message = accountModelsRequest(raw, randomUUID());
    const failed = (code: "unsupported" | "network" | "not_found", detail: string) => ({ type: "agent.account.api.models.result", requestId: message.requestId, ok: false, models: [], error: { code, message: detail } });
    if (!store.snapshot().daemon.capabilities?.includes("agent.account.api.models")) return failed("unsupported", "请升级 daemon 后拉取模型 / Upgrade the daemon to fetch models");
    if (message.accountId && !store.snapshot().accounts.some((account) => account["id"] === message.accountId)) return failed("not_found", "账号不存在 / Account not found");
    try {
      return accountModelsResult(await runtime.request("/_prospero/control/accounts", { method: "POST", body: message, timeoutMs: 35_000, acceptJsonError: true }), message.requestId);
    } catch {
      return failed("network", "无法读取模型目录，请重试 / Unable to fetch the model catalog; retry");
    }
  });
  ipcMain.handle("model-source:action", async (_event, raw: unknown) => {
    const message = modelSourceRequest(raw, randomUUID());
    const failed = (code: "unsupported" | "network", detail: string) => ({ type: "model.source.result", requestId: message.requestId, ok: false, error: { code, message: detail } });
    if (!store.snapshot().daemon.capabilities?.includes("model.sources.v1")) return failed("unsupported", "请更新 daemon 后使用模型源 / Update the daemon to use model sources");
    const execute = async () => {
      try {
        const result = modelSourceResult(await runtime.request("/_prospero/control/model-sources", { method: "POST", body: message, timeoutMs: 45_000, acceptJsonError: true }), message.requestId, message.action.kind);
        if (result.accounts) store.setAccounts(result.accounts);
        if (result.sources && result.ok) sendToMainWindow("model-source:changed", result.sources);
        return result;
      } catch { return failed("network", "模型源请求失败，请刷新确认后重试 / Model source request failed; refresh before retrying"); }
    };
    return message.action.kind === "list" || message.action.kind === "models" ? execute() : enqueueAccountAction(execute);
  });
  ipcMain.handle("bots:work", async (event, parent: string, action: WorkCommand) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame || !RUST_BACKEND)
      throw new Error("Invalid Bot window");
    try {
      botWork.start();
      return await botWork.command(parent, action);
    } catch {
      throw new Error("暂时无法发送，请检查本地连接后重试。");
    }
  });
  ipcMain.handle("bots:action", async (_event, raw: unknown) => {
    const message = botActionRequest(raw, randomUUID());
    const failed = (code: string, detail: string) => ({ type: "bot.result", requestId: message.requestId, ok: false, error: { code, message: detail } });
    if (!store.snapshot().daemon.capabilities?.includes("bots.v1")) {
      return failed("unsupported", "请更新 daemon 后使用 Bot 模式 / Update the daemon to use Bot mode");
    }
    try {
      const result = botActionResult(
        await runtime.request("/_prospero/control/bots", { method: "POST", body: message, timeoutMs: 45_000, acceptJsonError: true }),
        message.requestId,
      );
      if (result.ok && result.bots) {
        sendToMainWindow("bots:changed", result.bots);
      }
      return result;
    } catch {
      return failed("network", "Bot 服务请求失败，请确认 daemon 正在运行后重试 / Bot request failed; ensure daemon is running and retry");
    }
  });
  ipcMain.handle("swarm:action", async (event, raw: unknown) => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) {
      return { ok: false, error: { code: "forbidden", message: "无效的窗口 / Invalid window" } };
    }
    let action: SwarmAction;
    try {
      action = swarmActionRequest(raw);
    } catch (error) {
      return {
        ok: false,
        error: {
          code: "invalid_request",
          message: error instanceof Error ? error.message : "Swarm 请求无效 / Invalid swarm request",
        },
      };
    }
    if (!store.snapshot().daemon.capabilities?.includes("swarm.v1")) {
      return {
        ok: false,
        error: {
          code: "unsupported",
          message: "请更新 daemon 后使用 Swarm 模式 / Update the daemon to use Swarm mode",
        },
      };
    }
    try {
      const timeoutMs =
        action.kind === "create" || action.kind === "add" || action.kind === "model" || action.kind === "kill"
          ? 180_000
          : 45_000;
      const result = swarmActionResult(
        await runtime.request("/_prospero/control/swarms", {
          method: "POST",
          body: action as unknown as JsonObject,
          timeoutMs,
          acceptJsonError: true,
        }),
      );
      if (result.ok && isSwarmMutationAction(action)) {
        const swarmId = "swarmId" in action ? action.swarmId : result.swarm?.swarm.id;
        sendToMainWindow("swarm:changed", {
          kind: action.kind,
          ...(swarmId ? { swarmId } : {}),
          ...(result.swarms ? { swarms: result.swarms } : {}),
          ...(result.swarm ? { swarm: result.swarm } : {}),
        } satisfies SwarmChangedEvent);
      }
      return result;
    } catch (error) {
      return {
        ok: false,
        error: {
          code: "network",
          message:
            error instanceof Error && error.message.trim()
              ? error.message
              : "Swarm 服务请求失败，请确认 daemon 正在运行后重试 / Swarm request failed; ensure daemon is running and retry",
        },
      };
    }
  });
  ipcMain.handle("swarm:screenshot", async (event, rawPath: unknown, rawSwarmId: unknown): Promise<SwarmScreenshotReadResult> => {
    if (event.sender !== mainWindow?.webContents || event.senderFrame !== event.sender.mainFrame) {
      return { ok: false, error: "无效的窗口 / Invalid window" };
    }
    if (typeof rawPath !== "string" || !rawPath.trim() || rawPath.length > 4096 || rawPath.includes("\0") || !isAbsolute(rawPath)) {
      return { ok: false, error: "截图路径无效 / Invalid screenshot path" };
    }
    const mimeMap: Record<string, string> = {
      ".png": "image/png",
      ".jpg": "image/jpeg",
      ".jpeg": "image/jpeg",
      ".gif": "image/gif",
      ".webp": "image/webp",
      ".bmp": "image/bmp",
    };
    const mimeType = mimeMap[extname(rawPath).toLowerCase()];
    if (!mimeType) {
      return { ok: false, error: "不支持的截图格式 / Unsupported screenshot format" };
    }
    let realTarget: string;
    try {
      realTarget = realpathSync(rawPath);
    } catch {
      return { ok: false, error: "截图文件不存在 / Screenshot file not found" };
    }
    const snapshot = store.snapshot();
    const knownRoots = [
      ...snapshot.projects,
      ...snapshot.daemon.sessions.map((session) => session.cwd),
      ...snapshot.orchestration.worktreeAssets
        .map((asset) => (typeof asset["path"] === "string" ? asset["path"] : ""))
        .filter(Boolean),
      rustHome,
      legacyHome,
    ];
    const isWithinKnownRoot = knownRoots.some((root) => {
      try {
        const realRoot = realpathSync(root);
        const rel = relative(realRoot, realTarget);
        return rel === "" || (!rel.startsWith("..") && !isAbsolute(rel));
      } catch {
        return false;
      }
    });
    let authorized = isWithinKnownRoot;
    if (!authorized && typeof rawSwarmId === "string" && rawSwarmId.trim() && snapshot.daemon.capabilities?.includes("swarm.v1")) {
      try {
        const res = swarmActionResult(
          await runtime.request("/_prospero/control/swarms", {
            method: "POST",
            body: { kind: "get", swarmId: rawSwarmId.trim() },
            timeoutMs: 15_000,
            acceptJsonError: true,
          }),
        );
        if (res.ok && res.swarm) {
          const candidatePaths = [
            ...res.swarm.screenshots.map((shot) => shot.path),
            ...res.swarm.posts.flatMap((post) => post.screenshots.map((shot) => shot.path)),
          ];
          authorized = candidatePaths.some((candidate) => {
            try {
              return realpathSync(candidate) === realTarget;
            } catch {
              return resolve(candidate) === resolve(rawPath);
            }
          });
        }
      } catch {
        authorized = false;
      }
    }
    if (!authorized) {
      return { ok: false, error: "截图路径未授权 / Screenshot path is not authorized" };
    }
    try {
      const stat = statSync(realTarget);
      if (!stat.isFile() || stat.size > 15 * 1024 * 1024) {
        return { ok: false, error: "截图文件过大或无效 / Screenshot file is invalid or exceeds 15 MB" };
      }
      const dataUrl = `data:${mimeType};base64,${readFileSync(realTarget).toString("base64")}`;
      return { ok: true, dataUrl, mimeType };
    } catch {
      return { ok: false, error: "无法读取截图文件 / Failed to read screenshot file" };
    }
  });
  const accountConfiguration = async (raw: unknown, write: boolean) => {
    const message = accountConfigRequest(raw, randomUUID(), write);
    const failed = (code: "unsupported" | "network" | "not_found", detail: string) => ({ type: "agent.account.config.result", requestId: message.requestId, ok: false, error: { code, message: detail } });
    if (!store.snapshot().daemon.capabilities?.includes("agent.account.config")) return failed("unsupported", "请升级 daemon 后编辑高级配置 / Upgrade the daemon to edit advanced configuration");
    if (!store.snapshot().accounts.some((account) => account["id"] === message.accountId)) return failed("not_found", "账号不存在 / Account not found");
    try {
      return accountConfigResult(await runtime.request("/_prospero/control/accounts", { method: "POST", body: message, timeoutMs: 35_000, acceptJsonError: true }), message.requestId, message.accountId);
    } catch {
      return failed("network", "无法读取或保存配置，请重试 / Unable to read or save configuration; retry");
    }
  };
  ipcMain.handle("account:config:get", (_event, accountId: unknown) => accountConfiguration({ accountId }, false));
  ipcMain.handle("account:config:set", (_event, raw: unknown) => enqueueAccountAction(() => accountConfiguration(raw, true)));
  ipcMain.handle("account:action", (_event, raw: unknown) => enqueueAccountAction(async () => {
    const message = requireObject(raw);
    if (typeof message["type"] !== "string" || !ACCOUNT_METHODS.has(message["type"])) throw new Error("不支持的账号操作");
    if (message["type"] !== "agent.accounts.list" && message["type"] !== "agent.account.create" && message["type"] !== "agent.account.api.create") {
      const accountId = requireId(message["accountId"], "账号");
      const account = store.snapshot().accounts.find((item) => item["id"] === accountId);
      if (!account) throw new Error("账号不存在");
      if (message["type"] === "agent.account.delete") {
        if (account["managed"] !== true) throw new Error("本机默认账号不能删除");
        const confirmation = await dialog.showMessageBox(mainWindow!, { type: "warning", title: "删除 Agent 账号", message: `确认删除“${String(account["name"] ?? accountId)}”？`, detail: "账号的独立凭据与配置将被删除，项目文件不会受到影响。", buttons: ["取消", "确认删除"], defaultId: 0, cancelId: 0 });
        if (confirmation.response !== 1) return { ok: false, cancelled: true };
      }
    }
    const result = await runtime.request("/_prospero/control/accounts", { method: "POST", body: message, ...(message["type"] === "agent.account.api.test" ? { timeoutMs: message["scope"] === "engine" ? 90_000 : 45_000 } : {}) });
    if (Array.isArray(result?.["accounts"])) store.setAccounts(result["accounts"]);
    return result;
  }));
  ipcMain.handle("device:pair", async (_event, raw: unknown) => {
    const input = requireObject(raw);
    const name = typeof input["name"] === "string" ? input["name"].trim().slice(0, 80) : "Windows device";
    const payload = { name: name || "Windows device", allowShell: input["allowShell"] === true, allowOrchestration: input["allowOrchestration"] === true };
    if (runtime instanceof RustRuntime) return runtime.createPairing(payload);
    const args = ["pair", "--name", payload.name];
    if (!payload.allowShell) args.push("--no-shell");
    if (!payload.allowOrchestration) args.push("--no-orchestration");
    const result = await runtime.runCli(args);
    if (result.code !== 0) throw new Error(result.output || "配对失败");
    const uri = result.output.match(/prospero:\/\/\S+/)?.[0];
    return { output: result.output, uri };
  });
  ipcMain.handle("device:revoke", async (_event, raw: unknown) => {
    const input = requireObject(raw);
    const id = requireId(input["id"], "设备");
    if (typeof input["name"] !== "string" || !input["name"].trim()) throw new Error("设备名无效");
    const name = input["name"].trim();
    const confirmation = await dialog.showMessageBox(mainWindow!, { type: "warning", title: "撤销设备", message: `确认撤销“${name}”？`, detail: "撤销后，该设备需要重新配对才能访问 Prospero。", buttons: ["取消", "确认撤销"], defaultId: 0, cancelId: 0 });
    if (confirmation.response !== 1) return { ok: false, output: "", cancelled: true };
    if (runtime instanceof RustRuntime) return runtime.revokeDevice(id);
    const result = await runtime.runCli(["revoke", "--id", id]);
    return { ok: result.code === 0, output: result.output };
  });
  ipcMain.handle("relay:action", async (_event, raw: unknown) => {
    const input = requireObject(raw);
    const action = input["action"];
    if (action !== "status" && action !== "enable" && action !== "disable" && action !== "rotate-key") throw new Error("Relay 操作无效");
    const args = ["relay", action];
    if (action === "status") args.push("--json");
    if (action === "rotate-key") {
      const confirmation = await dialog.showMessageBox(mainWindow!, { type: "warning", title: "轮换 Relay 密钥", message: "所有设备都需要重新配对", buttons: ["取消", "轮换密钥"], defaultId: 0, cancelId: 0 });
      if (confirmation.response !== 1) return { ok: false, cancelled: true };
      args.push("--yes");
    }
    if (action === "enable" && typeof input["url"] === "string" && input["url"].trim()) args.push("--url", input["url"].trim());
    const result = await runtime.runCli(args);
    if (result.code !== 0) throw new Error(result.output || "Relay 操作失败");
    if (action === "status") {
      try { return JSON.parse(result.output) as JsonObject; } catch { throw new Error("无法解析 Relay 状态"); }
    }
    return { ok: true, output: result.output };
  });
  ipcMain.handle("settings:update", async (_event, raw: unknown) => {
    const patch = desktopSettingsPatch(requireObject(raw), process.platform);
    const previous = store.snapshot();
    if (patch.daemonBackend !== undefined && patch.daemonBackend !== previous.settings.daemonBackend) {
      switchBackend(patch.daemonBackend, previous);
      return { settings: store.settingsSnapshot() };
    }
    if (patch.fullAccessPermission !== undefined && patch.fullAccessPermission !== previous.settings.fullAccessPermission && previous.daemon.running && !previous.daemon.managed) {
      throw new Error("当前 daemon 由外部进程管理，请先在原启动位置停止它再修改完整访问权限");
    }
    const next = store.updateSettings(patch);
    if (next.settings.theme !== previous.settings.theme) applyTheme(next.settings);
    if (next.settings.launchAtLogin !== previous.settings.launchAtLogin) app.setLoginItemSettings({ openAtLogin: next.settings.launchAtLogin, args: ["--background"] });
    if (next.settings.fullAccessPermission !== previous.settings.fullAccessPermission && previous.daemon.running) {
      const restarted = await runtime.restart();
      if (!restarted.ok) {
        store.updateSettings({ fullAccessPermission: previous.settings.fullAccessPermission });
        await runtime.start();
        throw new Error(restarted.error || "应用完整访问权限失败");
      }
      return { settings: store.settingsSnapshot() };
    }
    return { settings: next.settings };
  });
  ipcMain.handle("logs:clear", async () => {
    const confirmation = await dialog.showMessageBox(mainWindow!, { type: "warning", title: "清空诊断日志", message: "确定清空全部诊断日志吗？", detail: "此操作无法撤销。", buttons: ["取消", "确认清空"], defaultId: 0, cancelId: 0 });
    if (confirmation.response !== 1) return { ok: false, cancelled: true };
    store.clearLogs();
    return { ok: true };
  });
}

function teardownDesktopSubsystems(): void {
  quitState = "tearing_down";
  botWork.stop();
  remoteShellManager.close();
  nativeGhosttyManager.closeAll();
  terminalStreamBridge.closeAll();
  browserManager.destroy();
  void browserBridge.stop();
}

app.on("before-quit", () => { if (quitState !== "tearing_down") quitState = "confirming_unload"; });
app.on("window-all-closed", () => { /* The window close handler applies the background-running preference. */ });
app.on("activate", () => {
  showMainWindow();
});

/**
 * 不开窗口的环境自检。
 *
 * GUI 起不来时(找不到 node、daemon 没构建、PROSPERO_HOME 权限不对)界面上
 * 只有一句语焉不详的失败,而这些恰恰都是在终端里一眼能看清的事实。
 */
function runSelfCheck(): void {
  const daemonEntry = runtime.describeRuntime();
  const snapshot = store.snapshot();
  const runtimeSwitch = snapshot.daemon.runtime;
  const lines = [
    "Prospero 桌面端自检",
    `  平台:     ${process.platform} ${process.arch}`,
    `  打包:     ${app.isPackaged ? "已打包" : "开发模式"}`,
    `  后端:     ${runtimeSwitch?.backend ?? (RUST_BACKEND ? "rust" : "legacy")} (${runtimeSwitch?.selectionReason ?? backendSelection.reason})`,
    `  强制:     ${runtimeSwitch?.forced ? "是" : "否"}`,
    `  Rust:     ${runtimeSwitch?.rustAvailable ? "可用" : "不可用"} ${runtimeSwitch?.rustBinary ?? RUST_BINARY}`,
    `  node:     ${RUNTIME_NODE ?? "❌ 找不到"}`,
    `  daemon:   ${daemonEntry ?? "❌ 找不到 dist/cli.js"}`,
    `  PATH:     ${RUNTIME_PATH ?? process.env["PATH"] ?? ""}`,
    `  home:     ${store.home}`,
    `  端口:     ${String(snapshot.daemon.port)}`,
    `  监听:     ${snapshot.settings.daemonBind === "0.0.0.0" ? "全部网卡" : snapshot.settings.daemonBind}`,
    `  运行中:   ${snapshot.daemon.running ? `是(pid ${String(snapshot.daemon.pid ?? 0)})` : "否"}`,
    `  会话:     ${String(snapshot.daemon.sessions.length)} 个`,
    `  已配对:   ${String(snapshot.devices.length)} 台`,
    ...(runtimeSwitch?.lastRollbackReason ? [`  最近回滚: ${runtimeSwitch.lastRollbackReason}`] : []),
  ];
  process.stdout.write(`${lines.join("\n")}\n`);
}

void app.whenReady().then(async () => {
  if (!primaryInstance) return;
  if (REQUIRE_RUST_BACKEND && !RUST_BACKEND) throw new Error("Rust backend is required for this run");
  if (SELF_CHECK) {
    runSelfCheck();
    quitState = "tearing_down";
    app.exit(0);
    return;
  }
  app.setAppUserModelId("ai.prospero.desktop");
  installApplicationMenu();
  installIpc();
  if (!SMOKE_TEST) {
    await browserBridge.start().catch((error: unknown) => {
      const detail = error instanceof Error ? error.message : String(error);
      try { store.appendLog(`[browser-bridge] failed to start: ${detail}\n`); } catch {}
    });
  }
  applyTheme(store.settingsSnapshot());
  mainWindow = createWindow();
  nativeTheme.on("updated", () => applyTheme(store.settingsSnapshot()));
  createTray();
  store.on("changed", broadcastSnapshot);
  if (!RUST_BACKEND) setInterval(() => broadcastSnapshot(store.snapshot()), 1_000).unref();
  if (process.argv.includes("--background")) mainWindow.hide();
  {
    const started = await ensureDaemonStarted();
    // daemon 一就绪就把账号列表灌进 store。以前它只在"账号"页被打开时才填充
    // (setAccounts 的唯一调用点在 account:action 的响应里),于是冷启动后直接去
    // 新建会话,账号下拉框是空的、只有一行"没有可用账号"。
    if (started.ok) void refreshAccounts();
    if (started.ok && RUST_BACKEND && !SMOKE_TEST) {
      try { botWork.start(); } catch { console.warn("Bot task state unavailable"); }
    }
    // 冒烟测试那一步的名字就是"Start packaged UI and its bundled daemon" ——
    // 跳过启动的话它只验证了一个空壳 UI。daemon 起不来必须让进程非零退出,
    // 由 CI 的退出码来兜;runtime.start() 是等到 /control/health 应答才返回的,
    // 所以"返回 ok"本身就是打包产物里 daemon 可用的证据。
    if (SMOKE_TEST) {
      if (!started.ok) throw new Error(`bundled daemon failed to start: ${started.error ?? "unknown error"}`);
      process.stdout.write("Prospero bundled daemon ready\n");
    }
  }
  if (!RUST_BACKEND) legacyProjection.start();
  await runDesktopSelfCheck(mainWindow);
}).catch((error: unknown) => {
  const detail = error instanceof Error ? error.stack ?? error.message : String(error);
  try { store.appendLog(`[desktop] startup failed: ${detail}\n`); store.flushLogs(); } catch { /* Preserve the original startup failure. */ }
  process.stderr.write(`Prospero desktop startup failed: ${detail}\n`);
  quitState = "tearing_down";
  app.exit(1);
});

app.on("will-quit", (event) => {
  teardownDesktopSubsystems();
  sessionPageRequests.cancelAll();
  legacyProjection.stop();
  if (runtime.managed || runtime instanceof RustRuntime) {
    event.preventDefault();
    const flush = runtime instanceof RustRuntime ? runtime.flushTerminalRecovery() : Promise.resolve();
    void flush.catch(() => undefined).then(() => runtime.managed ? runtime.stop() : undefined)
      .finally(() => { quitState = "tearing_down"; app.exit(0); });
  }
});
