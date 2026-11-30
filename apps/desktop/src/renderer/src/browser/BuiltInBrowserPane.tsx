import { useCallback, useEffect, useId, useRef, useState } from "react";
import {
  ArrowLeft,
  ArrowRight,
  Bug,
  ExternalLink,
  Globe,
  Plus,
  RotateCw,
  ShieldAlert,
  Square,
  Terminal,
  Trash2,
  UserCheck,
  X,
} from "lucide-react";
import type {
  BrowserConsoleEntry,
  BrowserNetworkEntry,
  BrowserStateSnapshot,
} from "../../../shared/browser";
import { Button } from "../components/ui/button";
import { Input } from "../components/ui/input";
import { Badge } from "../components/ui/badge";
import { useLocale } from "../locale";
import { overlayCovers, subscribeOverlayLayoutChanges } from "../lib/native-overlay";
import { displayError } from "../state";
import { cn } from "../lib/utils";

const QUICK_URLS = [
  "http://localhost:3000",
  "http://localhost:5173",
  "http://localhost:8080",
];

export function BuiltInBrowserPane({ active }: { active: boolean }) {
  const { t } = useLocale();
  const [state, setState] = useState<BrowserStateSnapshot>({
    tabs: [],
    activeTabId: undefined,
    devMode: false,
    trustedHosts: [],
    devToolsOpen: false,
    consoleCount: 0,
    consoleErrorCount: 0,
    networkCount: 0,
    networkErrorCount: 0,
  });
  const [address, setAddress] = useState("");
  const [telemetryOpen, setTelemetryOpen] = useState<"console" | "network" | null>(null);
  const [consoleEntries, setConsoleEntries] = useState<BrowserConsoleEntry[]>([]);
  const [networkEntries, setNetworkEntries] = useState<BrowserNetworkEntry[]>([]);
  const [error, setError] = useState<string>();
  const [occluded, setOccluded] = useState(false);
  const [handoffNote, setHandoffNote] = useState("");
  const viewportRef = useRef<HTMLDivElement>(null);
  const wasActiveRef = useRef(false);
  const ownerId = useId();

  const activeTab = state.tabs.find((item) => item.id === state.activeTabId);
  const hasActiveTab = Boolean(activeTab);

  useEffect(() => {
    let mounted = true;
    void window.prospero.browser
      .getState()
      .then((snapshot) => {
        if (mounted) {
          setState(snapshot);
          const tab = snapshot.tabs.find((item) => item.id === snapshot.activeTabId);
          setAddress(tab && tab.url !== "about:blank" ? tab.url : "");
        }
      })
      .catch((reason) => {
        if (mounted) setError(displayError(reason));
      });
    const unsubscribe = window.prospero.browser.subscribeState((snapshot) => {
      setState(snapshot);
    });
    return () => {
      mounted = false;
      unsubscribe();
    };
  }, []);

  useEffect(() => {
    setAddress(activeTab && activeTab.url !== "about:blank" ? activeTab.url : "");
  }, [activeTab?.id, activeTab?.url]);

  useEffect(() => {
    if (!telemetryOpen) return;
    let mounted = true;
    const refreshTelemetry = () => {
      if (telemetryOpen === "console") {
        void window.prospero.browser.getConsole(state.activeTabId).then((items) => {
          if (mounted) setConsoleEntries(items);
        });
      } else {
        void window.prospero.browser.getNetwork(state.activeTabId).then((items) => {
          if (mounted) setNetworkEntries(items);
        });
      }
    };
    refreshTelemetry();
    return () => {
      mounted = false;
    };
  }, [telemetryOpen, state.activeTabId, state.consoleCount, state.networkCount]);

  const syncBounds = useCallback(() => {
    const element = viewportRef.current;
    if (!active || !hasActiveTab || !element || !element.isConnected || document.hidden) {
      setOccluded(false);
      if (wasActiveRef.current) {
        wasActiveRef.current = false;
        void window.prospero.browser.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false, ownerId });
      }
      return;
    }
    const rect = element.getBoundingClientRect();
    const covered = overlayCovers(rect, element);
    setOccluded(covered);
    if (covered || rect.width < 4 || rect.height < 4) {
      if (wasActiveRef.current) {
        wasActiveRef.current = false;
        void window.prospero.browser.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false, ownerId });
      }
      return;
    }
    wasActiveRef.current = true;
    void window.prospero.browser.setBounds({
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height,
      visible: true,
      ownerId,
    });
  }, [active, hasActiveTab, ownerId]);

  useEffect(() => {
    syncBounds();
    if (!active || !hasActiveTab) return;
    const element = viewportRef.current;
    if (!element) return;
    const resizeObserver = new ResizeObserver(syncBounds);
    resizeObserver.observe(element);
    const unsubscribe = subscribeOverlayLayoutChanges({
      getElement: () => viewportRef.current,
      onFlush: syncBounds,
    });
    return () => {
      resizeObserver.disconnect();
      unsubscribe();
    };
  }, [active, hasActiveTab, syncBounds]);

  useEffect(
    () => () => {
      if (wasActiveRef.current) {
        wasActiveRef.current = false;
        void window.prospero.browser.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false, ownerId });
      }
    },
    [ownerId],
  );

  const run = async (fn: () => Promise<BrowserStateSnapshot>): Promise<void> => {
    setError(undefined);
    try {
      const next = await fn();
      setState(next);
    } catch (reason) {
      setError(displayError(reason));
    }
  };

  const handleNavigate = (targetUrl?: string): void => {
    const raw = (targetUrl ?? address).trim();
    if (!raw) return;
    void run(() => window.prospero.browser.navigate(raw, activeTab?.id));
  };

  const totalErrors = state.consoleErrorCount + state.networkErrorCount;

  return (
    <div className="built-in-browser-pane" data-slot="built-in-browser">
      <div className="browser-tabbar">
        <div className="browser-tabstrip" role="tablist" aria-label={t("内置浏览器标签", "Browser tabs")}>
          {state.tabs.map((tab) => {
            const isSelected = tab.id === state.activeTabId;
            return (
              <div
                key={tab.id}
                className={cn("browser-tab", isSelected && "is-active")}
                data-active={isSelected || undefined}
              >
                <button
                  type="button"
                  role="tab"
                  aria-selected={isSelected}
                  title={tab.url}
                  onClick={() => void run(() => window.prospero.browser.selectTab(tab.id))}
                  onAuxClick={(event) => {
                    if (event.button === 1) {
                      event.preventDefault();
                      void run(() => window.prospero.browser.closeTab(tab.id));
                    }
                  }}
                >
                  <Globe />
                  <span>{tab.title || tab.url || t("新标签页", "New Tab")}</span>
                </button>
                <button
                  type="button"
                  className="browser-tab-close"
                  aria-label={t("关闭标签页", "Close tab")}
                  title={t("关闭标签页", "Close tab")}
                  onClick={(event) => {
                    event.stopPropagation();
                    void run(() => window.prospero.browser.closeTab(tab.id));
                  }}
                >
                  <X />
                </button>
              </div>
            );
          })}
        </div>
        <Button
          size="icon-xs"
          variant="ghost"
          aria-label={t("新建标签页", "New tab")}
          title={t("新建标签页", "New tab")}
          onClick={() => void run(() => window.prospero.browser.newTab())}
        >
          <Plus />
        </Button>
      </div>

      <form
        className="browser-toolbar"
        onSubmit={(event) => {
          event.preventDefault();
          handleNavigate();
        }}
      >
        <div className="browser-nav-actions">
          <Button
            type="button"
            size="icon-xs"
            variant="ghost"
            disabled={!activeTab?.canGoBack}
            aria-label={t("后退", "Back")}
            title={t("后退", "Back")}
            onClick={() => void run(() => window.prospero.browser.back(activeTab?.id))}
          >
            <ArrowLeft />
          </Button>
          <Button
            type="button"
            size="icon-xs"
            variant="ghost"
            disabled={!activeTab?.canGoForward}
            aria-label={t("前进", "Forward")}
            title={t("前进", "Forward")}
            onClick={() => void run(() => window.prospero.browser.forward(activeTab?.id))}
          >
            <ArrowRight />
          </Button>
          <Button
            type="button"
            size="icon-xs"
            variant="ghost"
            disabled={!activeTab}
            aria-label={activeTab?.loading ? t("停止加载", "Stop") : t("刷新", "Reload")}
            title={activeTab?.loading ? t("停止加载", "Stop") : t("刷新", "Reload")}
            onClick={() =>
              void run(() =>
                activeTab?.loading
                  ? window.prospero.browser.stop(activeTab.id)
                  : window.prospero.browser.reload(activeTab?.id),
              )
            }
          >
            {activeTab?.loading ? <Square /> : <RotateCw />}
          </Button>
        </div>

        <Input
          className="browser-url-input"
          value={address}
          onChange={(event) => setAddress(event.target.value)}
          placeholder="http://localhost:3000"
          aria-label={t("网页地址", "Browser address")}
          spellCheck={false}
        />

        <div className="browser-tool-actions">
          <Button
            type="button"
            size="xs"
            variant={state.devMode ? "secondary" : "ghost"}
            aria-pressed={state.devMode}
            title={t(
              "允许 Agent 在本地 localhost 自动执行 CDP 脚本（外部站点仍需授权确认）",
              "Allow Agent CDP eval on localhost automatically (external hosts still prompt)",
            )}
            onClick={() => void run(() => window.prospero.browser.setDevMode(!state.devMode))}
          >
            <Bug />
            <span>Dev</span>
          </Button>
          <Button
            type="button"
            size="xs"
            variant={telemetryOpen ? "secondary" : "ghost"}
            aria-pressed={Boolean(telemetryOpen)}
            title={t("查看 Console 与 Network 日志", "Inspect Console & Network logs")}
            onClick={() => setTelemetryOpen((current) => (current ? null : "console"))}
          >
            <Terminal />
            {totalErrors > 0 && <Badge variant="destructive">{totalErrors}</Badge>}
          </Button>
          <Button
            type="button"
            size="icon-xs"
            variant={state.devToolsOpen ? "secondary" : "ghost"}
            disabled={!activeTab}
            aria-label={t("开发者工具", "Toggle DevTools")}
            title={t("开发者工具", "Toggle DevTools")}
            onClick={() => void run(() => window.prospero.browser.toggleDevTools(activeTab?.id))}
          >
            <span className="browser-devtools-label">DT</span>
          </Button>
          <Button
            type="button"
            size="icon-xs"
            variant="ghost"
            disabled={!activeTab?.url || activeTab.url === "about:blank"}
            aria-label={t("在系统浏览器打开", "Open in system browser")}
            title={t("在系统浏览器打开", "Open in system browser")}
            onClick={() => {
              if (activeTab?.url) void window.prospero.openExternal(activeTab.url);
            }}
          >
            <ExternalLink />
          </Button>
        </div>
      </form>

      {state.agentActivity && (
        <div className="browser-banner is-agent" role="status">
          <span>
            {t("Agent 正在操作浏览器", "Agent controlling browser")}: <code>{state.agentActivity.action}</code>
            {state.agentActivity.detail ? ` · ${state.agentActivity.detail}` : ""}
          </span>
        </div>
      )}

      {state.pendingApproval && (
        <div className="browser-banner is-approval" role="alert" aria-label={t("浏览器权限确认", "Browser approval")}>
          <div className="browser-banner-copy">
            <ShieldAlert />
            <span>
              {t("Agent 请求在外部站点执行操作", "Agent requests browser action on external host")}:{" "}
              <strong>{state.pendingApproval.host || state.pendingApproval.url}</strong> —{" "}
              {state.pendingApproval.detail}
            </span>
          </div>
          <div className="browser-banner-actions">
            <Button
              size="xs"
              variant="default"
              onClick={() =>
                void run(() =>
                  window.prospero.browser.resolveApproval(state.pendingApproval!.id, "allow_once"),
                )
              }
            >
              {t("本次允许", "Allow once")}
            </Button>
            {state.pendingApproval.host && state.pendingApproval.action !== "eval" && (
              <Button
                size="xs"
                variant="secondary"
                onClick={() =>
                  void run(() =>
                    window.prospero.browser.resolveApproval(state.pendingApproval!.id, "allow_host"),
                  )
                }
              >
                {t("信任此域名", "Trust host")}
              </Button>
            )}
            <Button
              size="xs"
              variant="ghost"
              onClick={() =>
                void run(() =>
                  window.prospero.browser.resolveApproval(state.pendingApproval!.id, "deny"),
                )
              }
            >
              {t("拒绝", "Deny")}
            </Button>
          </div>
        </div>
      )}

      {state.humanTakeover && (
        <div className="browser-banner is-handoff" role="status">
          <div className="browser-banner-copy">
            <UserCheck />
            <span>{state.humanTakeover.reason}</span>
          </div>
          <div className="browser-banner-actions">
            <Input
              className="browser-handoff-note"
              value={handoffNote}
              onChange={(event) => setHandoffNote(event.target.value)}
              placeholder={t("可选备注…", "Optional note…")}
            />
            <Button
              size="xs"
              variant="default"
              onClick={() => {
                const note = handoffNote.trim() || undefined;
                setHandoffNote("");
                void run(() =>
                  window.prospero.browser.resolveHumanTakeover(state.humanTakeover!.id, note),
                );
              }}
            >
              {t("我已完成，继续", "Done, continue")}
            </Button>
          </div>
        </div>
      )}

      {(error || activeTab?.lastError) && (
        <div className="browser-banner is-error" role="alert">
          <span>{error || activeTab?.lastError}</span>
          <div className="browser-banner-actions">
            {activeTab?.lastError && (
              <Button
                size="xs"
                variant="ghost"
                onClick={() => void run(() => window.prospero.browser.closeTab(activeTab.id))}
              >
                {t("关闭标签", "Close tab")}
              </Button>
            )}
            {error && (
              <Button size="xs" variant="ghost" aria-label={t("关闭提示", "Dismiss error")} onClick={() => setError(undefined)}>
                <X />
              </Button>
            )}
          </div>
        </div>
      )}

      <div ref={viewportRef} className="browser-viewport">
        {!activeTab ? (
          <div className="browser-empty-state">
            <Globe />
            <strong>{t("内置开发者浏览器", "Built-in Developer Browser")}</strong>
            <p>
              {t(
                "可在此直接预览 localhost 或网页，并由 Agent 通过 MCP / CLI 自动抓取快照、点击交互、查看 Console 与 Network。",
                "Preview localhost or web pages side-by-side while Agents inspect snapshots, interact, and read Console & Network via MCP / CLI.",
              )}
            </p>
            <div className="browser-quick-links">
              {QUICK_URLS.map((preset) => (
                <Button
                  key={preset}
                  size="xs"
                  variant="outline"
                  onClick={() => void run(() => window.prospero.browser.newTab(preset))}
                >
                  {preset}
                </Button>
              ))}
            </div>
          </div>
        ) : occluded ? (
          <div className="browser-occluded-hint">
            {t("弹窗打开时已暂时隐藏网页原生视图", "Browser view paused while overlay is open")}
          </div>
        ) : null}
      </div>

      {telemetryOpen && (
        <div className="browser-telemetry-drawer">
          <div className="browser-telemetry-tabs">
            <button
              type="button"
              className={cn(telemetryOpen === "console" && "is-active")}
              onClick={() => setTelemetryOpen("console")}
            >
              Console ({state.consoleCount})
            </button>
            <button
              type="button"
              className={cn(telemetryOpen === "network" && "is-active")}
              onClick={() => setTelemetryOpen("network")}
            >
              Network ({state.networkCount})
            </button>
            <Button
              size="icon-xs"
              variant="ghost"
              className="ml-auto"
              aria-label={t("清空日志", "Clear telemetry")}
              onClick={() => void run(() => window.prospero.browser.clearTelemetry(state.activeTabId))}
            >
              <Trash2 />
            </Button>
            <Button
              size="icon-xs"
              variant="ghost"
              aria-label={t("关闭面板", "Close drawer")}
              onClick={() => setTelemetryOpen(null)}
            >
              <X />
            </Button>
          </div>
          <div className="browser-telemetry-list">
            {telemetryOpen === "console" ? (
              consoleEntries.length === 0 ? (
                <p className="browser-telemetry-empty">{t("暂无控制台日志", "No console output")}</p>
              ) : (
                consoleEntries.map((entry) => (
                  <div key={entry.id} className={cn("browser-telemetry-row", `level-${entry.level}`)}>
                    <span className="browser-telemetry-tag">{entry.level}</span>
                    <span className="browser-telemetry-text">{entry.text}</span>
                  </div>
                ))
              )
            ) : networkEntries.length === 0 ? (
              <p className="browser-telemetry-empty">{t("暂无网络请求记录", "No network requests")}</p>
            ) : (
              networkEntries.map((entry) => (
                <div
                  key={entry.id}
                  className={cn(
                    "browser-telemetry-row",
                    (entry.failed || (typeof entry.status === "number" && entry.status >= 400)) &&
                      "level-error",
                  )}
                >
                  <span className="browser-telemetry-tag">
                    {entry.failed ? "ERR" : entry.status ?? "…"}
                  </span>
                  <span className="browser-telemetry-method">{entry.method}</span>
                  <span className="browser-telemetry-text" title={entry.url}>
                    {entry.url}
                  </span>
                  {entry.durationMs !== undefined && (
                    <span className="browser-telemetry-ms">{entry.durationMs}ms</span>
                  )}
                </div>
              ))
            )}
          </div>
        </div>
      )}
    </div>
  );
}
