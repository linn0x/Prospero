export type BrowserTabInfo = {
  id: string;
  url: string;
  title: string;
  loading: boolean;
  canGoBack: boolean;
  canGoForward: boolean;
  lastError?: string;
};

export type BrowserConsoleEntry = {
  id: number;
  tabId: string;
  level: "log" | "info" | "warn" | "error" | "debug";
  text: string;
  timestamp: number;
  url?: string;
  line?: number;
};

export type BrowserNetworkEntry = {
  id: number;
  tabId: string;
  requestId: string;
  url: string;
  method: string;
  resourceType?: string;
  status?: number;
  statusText?: string;
  failed?: boolean;
  errorText?: string;
  timestamp: number;
  durationMs?: number;
};

export type BrowserBounds = {
  x: number;
  y: number;
  width: number;
  height: number;
  visible: boolean;
  ownerId?: string;
};

export type BrowserApprovalRequest = {
  id: string;
  action: string;
  url: string;
  host: string;
  detail: string;
  sessionId?: string;
  createdAt: number;
};

export type BrowserHumanTakeover = {
  id: string;
  tabId: string;
  url: string;
  reason: string;
  createdAt: number;
};

export type BrowserAgentActivity = {
  action: string;
  detail?: string | undefined;
  sessionId?: string | undefined;
  startedAt: number;
};

export type BrowserStateSnapshot = {
  tabs: BrowserTabInfo[];
  activeTabId: string | undefined;
  devMode: boolean;
  trustedHosts: string[];
  devToolsOpen: boolean;
  agentActivity?: BrowserAgentActivity;
  pendingApproval?: BrowserApprovalRequest;
  humanTakeover?: BrowserHumanTakeover;
  consoleCount: number;
  consoleErrorCount: number;
  networkCount: number;
  networkErrorCount: number;
};

export type BrowserActionName =
  | "tabs"
  | "open"
  | "navigate"
  | "new_tab"
  | "select_tab"
  | "close_tab"
  | "back"
  | "forward"
  | "reload"
  | "stop"
  | "snapshot"
  | "click"
  | "type"
  | "press"
  | "scroll"
  | "select"
  | "wait"
  | "screenshot"
  | "console"
  | "network"
  | "eval"
  | "handoff";

export type BrowserActionRequest = {
  action: BrowserActionName;
  params?: Record<string, unknown>;
  sessionId?: string;
};

export type BrowserActionResult = {
  ok: boolean;
  [key: string]: unknown;
};

export type BuiltInBrowserApi = {
  getState(): Promise<BrowserStateSnapshot>;
  setBounds(bounds: BrowserBounds): Promise<void>;
  newTab(url?: string): Promise<BrowserStateSnapshot>;
  selectTab(tabId: string): Promise<BrowserStateSnapshot>;
  closeTab(tabId: string): Promise<BrowserStateSnapshot>;
  navigate(url: string, tabId?: string): Promise<BrowserStateSnapshot>;
  back(tabId?: string): Promise<BrowserStateSnapshot>;
  forward(tabId?: string): Promise<BrowserStateSnapshot>;
  reload(tabId?: string): Promise<BrowserStateSnapshot>;
  stop(tabId?: string): Promise<BrowserStateSnapshot>;
  setDevMode(enabled: boolean): Promise<BrowserStateSnapshot>;
  toggleDevTools(tabId?: string): Promise<BrowserStateSnapshot>;
  getConsole(tabId?: string): Promise<BrowserConsoleEntry[]>;
  getNetwork(tabId?: string): Promise<BrowserNetworkEntry[]>;
  clearTelemetry(tabId?: string): Promise<BrowserStateSnapshot>;
  resolveApproval(id: string, decision: "allow_once" | "allow_host" | "deny"): Promise<BrowserStateSnapshot>;
  resolveHumanTakeover(id: string, note?: string): Promise<BrowserStateSnapshot>;
  subscribeState(listener: (state: BrowserStateSnapshot) => void): () => void;
  subscribeReveal(listener: (payload?: { urgent?: boolean }) => void): () => void;
};
