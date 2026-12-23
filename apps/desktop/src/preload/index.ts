import { contextBridge, ipcRenderer } from "electron";
import type { DesktopApi, DesktopSettings, DesktopSnapshotPatch, JsonObject, NativeTerminalShortcut, NativeTerminalState, SessionCreateInput, SessionPageRequest } from "../shared/types";
import type { AppMenuAction } from "../shared/window-menu";
import type { WindowAppearance } from "../shared/window-appearance";

// Apply appearance to the shared DOM without granting the renderer another
// native API. Starting opaque also avoids a transparent flash before IPC loads.
let appearance: WindowAppearance | undefined;
function applyAppearance(value: WindowAppearance): void {
  appearance = value;
  if (!document.documentElement) return;
  document.documentElement.dataset["nativeGlass"] = String(value.nativeGlass);
  document.documentElement.dataset["reducedTransparency"] = String(value.reducedTransparency);
  document.documentElement.dataset["highContrast"] = String(value.highContrast);
}
ipcRenderer.on("appearance:changed", (_event, value: WindowAppearance) => applyAppearance(value));
void ipcRenderer.invoke("appearance:get").then(applyAppearance).catch(() => { /* Retain opaque fallback. */ });
document.addEventListener("DOMContentLoaded", () => { if (appearance) applyAppearance(appearance); }, { once: true });

ipcRenderer.on("terminal:port", (event, value: unknown) => {
  if (!value || typeof value !== "object" || typeof (value as { requestId?: unknown }).requestId !== "string") return;
  const port = event.ports[0];
  if (!port) return;
  const requestId = (value as { requestId: string }).requestId;
  if (!/^[A-Za-z0-9._:-]{1,160}$/.test(requestId)) { try { port.close(); } catch {} return; }
  // The renderer matches its own nonce and checks event.source === window.
  // Only the port crosses this boundary; the socket and bearer token stay main-only.
  window.postMessage({ type: "terminal:port", requestId: (value as { requestId: string }).requestId }, "*", [port]);
});

const api: DesktopApi = {
  nativeTerminal: {
    available: () => ipcRenderer.invoke("native-terminal:available"),
    open: (sessionId, fontSize, fontFamily) => ipcRenderer.invoke("native-terminal:open", sessionId, fontSize, fontFamily),
    update: (id, bounds) => ipcRenderer.invoke("native-terminal:update", id, bounds),
    close: id => ipcRenderer.invoke("native-terminal:close", id),
    action: (id, action) => ipcRenderer.invoke("native-terminal:action", id, action),
    search: (id, value) => ipcRenderer.invoke("native-terminal:search", id, value),
    searchStep: (id, direction) => ipcRenderer.invoke("native-terminal:search-step", id, direction),
    inputText: (id, value) => ipcRenderer.invoke("native-terminal:input-text", id, value),
    subscribeState: listener => {
      const wrapped = (_event: Electron.IpcRendererEvent, value: { id: number; state: NativeTerminalState }): void => listener(value);
      ipcRenderer.on("native-terminal:state", wrapped);
      return () => ipcRenderer.removeListener("native-terminal:state", wrapped);
    },
    subscribeError: listener => {
      const wrapped = (_event: Electron.IpcRendererEvent, value: { id: number; message: string }): void => listener(value);
      ipcRenderer.on("native-terminal:error", wrapped);
      return () => ipcRenderer.removeListener("native-terminal:error", wrapped);
    },
    subscribeShortcut: listener => {
      const wrapped = (_event: Electron.IpcRendererEvent, value: NativeTerminalShortcut): void => listener(value);
      ipcRenderer.on("native-terminal:shortcut", wrapped);
      return () => ipcRenderer.removeListener("native-terminal:shortcut", wrapped);
    },
    subscribeFocus: listener => {
      const wrapped = (_event: Electron.IpcRendererEvent, value: { id: number; focused: boolean }): void => listener(value);
      ipcRenderer.on("native-terminal:focus", wrapped);
      return () => ipcRenderer.removeListener("native-terminal:focus", wrapped);
    },
  },
  listProjectFiles: (root, path) => ipcRenderer.invoke("project-tools:list", root, path),
  listProjectAllFiles: (root, query) => ipcRenderer.invoke("project-tools:all-files", root, query),
  readProjectFile: (root, path) => ipcRenderer.invoke("project-tools:read", root, path),
  mutateProjectFile: (root, mutation) => ipcRenderer.invoke("project-tools:file", root, mutation),
  searchProject: (root, query, options) => ipcRenderer.invoke("project-tools:search", root, query, options),
  cancelProjectSearch: () => ipcRenderer.invoke("project-tools:cancel-search"),
  getProjectGitStatus: root => ipcRenderer.invoke("project-tools:status", root),
  getProjectDiff: (root, path, staged) => ipcRenderer.invoke("project-tools:diff", root, path, staged),
  getProjectDiffContents: (root, path, staged) => ipcRenderer.invoke("project-tools:diff-contents", root, path, staged),
  getProjectGitHistory: root => ipcRenderer.invoke("project-tools:history", root),
  mutateProjectGit: (root, mutation) => ipcRenderer.invoke("project-tools:git", root, mutation),
  browser: {
    getState: () => ipcRenderer.invoke("browser:state"),
    setBounds: (bounds) => ipcRenderer.invoke("browser:bounds", bounds),
    newTab: (url) => ipcRenderer.invoke("browser:new-tab", url),
    selectTab: (tabId) => ipcRenderer.invoke("browser:select-tab", tabId),
    closeTab: (tabId) => ipcRenderer.invoke("browser:close-tab", tabId),
    navigate: (url, tabId) => ipcRenderer.invoke("browser:navigate", url, tabId),
    back: (tabId) => ipcRenderer.invoke("browser:back", tabId),
    forward: (tabId) => ipcRenderer.invoke("browser:forward", tabId),
    reload: (tabId) => ipcRenderer.invoke("browser:reload", tabId),
    stop: (tabId) => ipcRenderer.invoke("browser:stop", tabId),
    setDevMode: (enabled) => ipcRenderer.invoke("browser:dev-mode", enabled),
    toggleDevTools: (tabId) => ipcRenderer.invoke("browser:devtools", tabId),
    getConsole: (tabId) => ipcRenderer.invoke("browser:console", tabId),
    getNetwork: (tabId) => ipcRenderer.invoke("browser:network", tabId),
    clearTelemetry: (tabId) => ipcRenderer.invoke("browser:clear-telemetry", tabId),
    resolveApproval: (id, decision) => ipcRenderer.invoke("browser:resolve-approval", id, decision),
    resolveHumanTakeover: (id, note) => ipcRenderer.invoke("browser:resolve-handoff", id, note),
    subscribeState: (listener) => {
      const wrapped = (_event: Electron.IpcRendererEvent, value: Parameters<typeof listener>[0]) => listener(value);
      ipcRenderer.on("browser:state", wrapped);
      return () => ipcRenderer.removeListener("browser:state", wrapped);
    },
    subscribeReveal: (listener) => {
      const wrapped = (_event: Electron.IpcRendererEvent, payload?: { urgent?: boolean }) => listener(payload);
      ipcRenderer.on("browser:reveal", wrapped);
      return () => ipcRenderer.removeListener("browser:reveal", wrapped);
    },
  },
  modelSourceAction: action => ipcRenderer.invoke("model-source:action", action),
  subscribeModelSources: listener => {
    const wrapped = (_event: Electron.IpcRendererEvent, sources: Parameters<typeof listener>[0]) => listener(sources);
    ipcRenderer.on("model-source:changed", wrapped);
    return () => ipcRenderer.removeListener("model-source:changed", wrapped);
  },
  botWork: (parent, command) => ipcRenderer.invoke("bots:work", parent, command),
  onBotWorkChanged: listener => {
    const wrapped = (_event: Electron.IpcRendererEvent, change?: import("../shared/bot-work").WorkChange) => listener(change);
    ipcRenderer.on("bots:work-changed", wrapped);
    return () => ipcRenderer.removeListener("bots:work-changed", wrapped);
  },
  botAction: action => ipcRenderer.invoke("bots:action", action),
  subscribeBots: listener => {
    const wrapped = (_event: Electron.IpcRendererEvent, bots: Parameters<typeof listener>[0]) => listener(bots);
    ipcRenderer.on("bots:changed", wrapped);
    return () => ipcRenderer.removeListener("bots:changed", wrapped);
  },
  swarmAction: action => ipcRenderer.invoke("swarm:action", action),
  onSwarmsChanged: listener => {
    const wrapped = (_event: Electron.IpcRendererEvent, event: Parameters<typeof listener>[0]) => listener(event);
    ipcRenderer.on("swarm:changed", wrapped);
    return () => ipcRenderer.removeListener("swarm:changed", wrapped);
  },
  readSwarmScreenshot: (path, swarmId) => ipcRenderer.invoke("swarm:screenshot", path, swarmId),
  platform: process.platform,
  listNetworkInterfaces: () => ipcRenderer.invoke("network:interfaces"),
  openWindowMenu: (request) => ipcRenderer.invoke("window:menu", request),
  setMenuLanguage: language => ipcRenderer.send("menu:language", language),
  subscribeMenuAction: listener => {
    const wrapped = (_event: Electron.IpcRendererEvent, value: AppMenuAction): void => listener(value);
    ipcRenderer.on("menu:action", wrapped);
    return () => ipcRenderer.removeListener("menu:action", wrapped);
  },
  openExternal: (url: string) => ipcRenderer.invoke("external:open", url),
  readClipboard: () => ipcRenderer.invoke("clipboard:read"),
  saveTerminalClipboardImage: sessionId => ipcRenderer.invoke("terminal:clipboard-image", sessionId),
  openTerminalContextMenu: options => ipcRenderer.invoke("terminal:context-menu", options),
  openTerminalStream: (sessionId, requestId) => ipcRenderer.invoke("terminal:stream:open", sessionId, requestId),
  writeClipboard: (value: string) => ipcRenderer.invoke("clipboard:write", value),
  getSnapshot: () => ipcRenderer.invoke("snapshot:get"),
  subscribeSnapshot(listener) {
    const wrapped = (_event: Electron.IpcRendererEvent, patch: DesktopSnapshotPatch): void => listener(patch);
    ipcRenderer.on("snapshot:changed", wrapped);
    return () => ipcRenderer.removeListener("snapshot:changed", wrapped);
  },
  startDaemon: () => ipcRenderer.invoke("daemon:start"),
  stopDaemon: () => ipcRenderer.invoke("daemon:stop"),
  restartDaemon: () => ipcRenderer.invoke("daemon:restart"),
  chooseProject: () => ipcRenderer.invoke("project:choose"),
  forgetProject: (path: string) => ipcRenderer.invoke("project:forget", path),
  renameProject: (path: string, name: string) => ipcRenderer.invoke("project:rename", path, name),
  setProjectPinned: (path: string, pinned: boolean) => ipcRenderer.invoke("project:pin", path, pinned),
  setWorkspaceTabs: (input) => ipcRenderer.invoke("workspace:tabs:set", input),
  setSessionPinned: (sessionId: string, pinned: boolean) => ipcRenderer.invoke("session:pin", sessionId, pinned),
  setSessionArchived: (sessionId: string, archived: boolean, nativeId?: string) => ipcRenderer.invoke("session:archive", sessionId, archived, nativeId),
  nativeConversationCandidates: (sessionId: string, query: string) => ipcRenderer.invoke("session:native-candidates", sessionId, query),
  setSessionUnread: (sessionId: string, unread: boolean) => ipcRenderer.invoke("session:unread", sessionId, unread),
  forgetMissingSession: (sessionId: string) => ipcRenderer.invoke("session:missing", sessionId),
  renameSession: (sessionId: string, title: string) => ipcRenderer.invoke("session:rename", sessionId, title),
  revealPath: (path: string) => ipcRenderer.invoke("path:reveal", path),
  openWindowsTerminal: (path: string) => ipcRenderer.invoke("path:terminal", path),
  createSession: (input: SessionCreateInput) => ipcRenderer.invoke("session:create", input),
  createCrossModelChild: (sessionId, input) => ipcRenderer.invoke("session:cross-model-child", sessionId, input),
  listSessions: (request?: SessionPageRequest) => ipcRenderer.invoke("sessions:list", request),
  cancelSessionPage: (requestId: string) => ipcRenderer.invoke("sessions:cancel", requestId),
  readTimeline: (id, query, requestId) => ipcRenderer.invoke("timeline:read", id, query, requestId),
  readTimelineChanges: (id, after, requestId) => ipcRenderer.invoke("timeline:changes", id, after, requestId),
  lookupTimeline: (id, ids, requestId) => ipcRenderer.invoke("timeline:lookup", id, ids, requestId),
  readTimelineText: (id, record, query, requestId) => ipcRenderer.invoke("timeline:body", id, record, query, requestId),
  getSessionView: (sessionId: string, query?: Record<string, number>) => ipcRenderer.invoke("session:view", sessionId, query),
  cancelSessionView: (sessionId: string) => ipcRenderer.invoke("session:view:cancel", sessionId),
  interact: (sessionId: string, message: JsonObject) => ipcRenderer.invoke("session:interact", sessionId, message),
  forkSession: (sessionId: string) => ipcRenderer.invoke("session:fork", sessionId),
  interruptSession: (sessionId: string) => ipcRenderer.invoke("session:interrupt", sessionId),
  killSession: (sessionId: string) => ipcRenderer.invoke("session:kill", sessionId),
  getToolOutput: (sessionId: string, callId: string) => ipcRenderer.invoke("session:tool-output", sessionId, callId),
  getSubagentEvents: (sessionId: string, subagentId: string) => ipcRenderer.invoke("session:subagent", sessionId, subagentId),
  getUsage: (sessionId?: string) => ipcRenderer.invoke("usage:get", sessionId),
  getSkillSuggestions: (sessionId: string, query: string) => ipcRenderer.invoke("session:suggestions", sessionId, query),
  listSkills: (cwd: string) => ipcRenderer.invoke("skills:list", cwd),
  revealSkill: (path: string, cwd: string) => ipcRenderer.invoke("skills:reveal", path, cwd),
  getAgentModes: (sessionId: string) => ipcRenderer.invoke("session:modes", sessionId),
  setAgentMode: (sessionId: string, mode: string) => ipcRenderer.invoke("session:mode:set", sessionId, mode),
  getLaunchModels: (agent, accountId) => ipcRenderer.invoke("launch:models", agent, accountId),
  getAgentModels: (sessionId: string) => ipcRenderer.invoke("session:models", sessionId),
  setAgentModel: (sessionId: string, model: string, effort?: string) => ipcRenderer.invoke("session:model:set", sessionId, model, effort),
  switchAgentModelSource: (sessionId, input) => ipcRenderer.invoke("session:model-source:set", sessionId, input),
  orchestrationAction: (method: string, params: JsonObject) => ipcRenderer.invoke("orchestration:action", method, params),
  getOrchestrationTask: (taskId: string) => ipcRenderer.invoke("orchestration:task", taskId),
  getOrchestrationRunTasks: (runId: string) => ipcRenderer.invoke("orchestration:run-tasks", runId),
  saveWorkflowTemplate: (template) => ipcRenderer.invoke("workflow-template:save", template),
  deleteWorkflowTemplate: (templateId: string) => ipcRenderer.invoke("workflow-template:delete", templateId),
  resolveGate: (gateId: string, decision: string) => ipcRenderer.invoke("orchestration:gate", gateId, decision),
  settleOrchestrationDispatch: (dispatchId: string, success: boolean, outcome: string) => ipcRenderer.invoke("orchestration:settle", dispatchId, success, outcome),
  accountAction: (message: JsonObject) => ipcRenderer.invoke("account:action", message),
  getAccountModels: (input) => ipcRenderer.invoke("account:models", input),
  getAccountConfig: (accountId) => ipcRenderer.invoke("account:config:get", accountId),
  setAccountConfig: (input) => ipcRenderer.invoke("account:config:set", input),
  pairDevice: (input) => ipcRenderer.invoke("device:pair", input),
  revokeDevice: (id: string, name: string) => ipcRenderer.invoke("device:revoke", { id, name }),
  relayAction: (input) => ipcRenderer.invoke("relay:action", input),
  updateSettings: (patch: Partial<DesktopSettings>) => ipcRenderer.invoke("settings:update", patch),
  clearLogs: () => ipcRenderer.invoke("logs:clear"),
  listRemoteHosts: () => ipcRenderer.invoke("remote-host:list"),
  importRemoteHost: (pairingUri: string) => ipcRenderer.invoke("remote-host:import", pairingUri),
  removeRemoteHost: (id: string) => ipcRenderer.invoke("remote-host:remove", id),
  connectRemoteHost: (id: string) => ipcRenderer.invoke("remote-shell:connect", id),
  listRemoteWorkspaces: () => ipcRenderer.invoke("remote-workspace:list"),
  listRemoteDirectories: (input) => ipcRenderer.invoke("remote-workspace:directories", input),
  addRemoteWorkspace: (input) => ipcRenderer.invoke("remote-workspace:add", input),
  forgetRemoteWorkspace: (id: string) => ipcRenderer.invoke("remote-workspace:forget", id),
  renameRemoteWorkspace: (id: string, name: string) => ipcRenderer.invoke("remote-workspace:rename", id, name),
  listRemoteWorkspaceShells: (id: string) => ipcRenderer.invoke("remote-workspace:shells", id),
  openRemoteWorkspace: (id: string, options) => ipcRenderer.invoke("remote-workspace:open", id, options),
  subscribeRemoteWorkspaces: (listener) => {
    const wrapped = (_event: Electron.IpcRendererEvent, workspaces: Parameters<typeof listener>[0]) => listener(workspaces);
    ipcRenderer.on("remote-workspace:changed", wrapped);
    return () => ipcRenderer.removeListener("remote-workspace:changed", wrapped);
  },
  createRemoteShell: (hostId: string, cwd?: string) => ipcRenderer.invoke("remote-shell:create", hostId, cwd),
  listRemoteShells: (hostId: string) => ipcRenderer.invoke("remote-shell:list", hostId),
  attachRemoteShell: (hostId: string, sid: string, ownerId?: string) => ipcRenderer.invoke("remote-shell:attach", hostId, sid, ownerId),
  detachRemoteShell: (hostId: string, sid: string, ownerId?: string) => ipcRenderer.invoke("remote-shell:detach", hostId, sid, ownerId),
  sendRemoteShellInput: (hostId: string, sid: string, dataB64: string, ownerId?: string) => ipcRenderer.invoke("remote-shell:input", hostId, sid, dataB64, ownerId),
  resizeRemoteShell: (hostId: string, sid: string, cols: number, rows: number, ownerId?: string) => ipcRenderer.invoke("remote-shell:resize", hostId, sid, cols, rows, ownerId),
  killRemoteShell: (hostId: string, sid: string) => ipcRenderer.invoke("remote-shell:kill", hostId, sid),
  disconnectRemoteHost: (id: string) => ipcRenderer.invoke("remote-shell:disconnect", id),
  subscribeRemoteShell(listener) {
    const wrapped = (_event: Electron.IpcRendererEvent, value: import("../shared/types").RemoteShellEvent): void => listener(value);
    ipcRenderer.on("remote-shell:event", wrapped);
    return () => ipcRenderer.removeListener("remote-shell:event", wrapped);
  },
};

contextBridge.exposeInMainWorld("prospero", Object.freeze(api));
