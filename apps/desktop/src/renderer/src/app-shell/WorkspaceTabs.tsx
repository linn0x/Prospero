import { memo, useLayoutEffect, useMemo, useRef } from "react";
import { sessionTabLabels } from "../workspace/session-tab-labels";
import { projectForSession } from "../workspace-sidebar-state";
import "./workspace-tabs.css";
import { Bot, Boxes, Pin, Plus, X } from "lucide-react";
import { TabStrip } from "../components/TabStrip";
import type { DesktopSnapshot, SessionInfo, SwarmSummary } from "../../../shared/types";
import { useLocale } from "../locale";
import { cn } from "../lib/utils";
import { isProsperoBotSession, sessionLabel, sessionStatusLabel, SessionAgentIcon, StatusMark } from "../workspace/session-presentation";
import { Spinner } from "../components/ui/spinner";

type WorkspaceTabsProps = {
  snapshot: DesktopSnapshot;
  openIds: string[];
  activeId: string | undefined;
  botSession?: SessionInfo | undefined;
  botBusy?: boolean | undefined;
  actionsContainer?: HTMLDivElement | null | undefined;
  swarms?: SwarmSummary[] | undefined;
  activeSwarmId?: string | undefined;
  onSelectBot?: (() => void) | undefined;
  onSelectSwarm?: ((swarmId: string) => void) | undefined;
  onCloseSwarm?: ((swarmId: string) => void) | undefined;
  onActivate: (id: string) => void;
  onClose: (id: string) => void;
  onTogglePin: (id: string) => void;
  onReorder: (ids: string[]) => void;
  onNewSession?: (project?: string) => void;
  onNewSwarm?: ((workspace?: string) => void) | undefined;
};

function projectForPath(projects: readonly string[], targetPath: string): string | undefined {
  const normalizedTarget = targetPath.toLocaleLowerCase();
  let match: string | undefined;
  for (const project of projects) {
    const normalized = project.toLocaleLowerCase();
    if (
      (normalizedTarget === normalized ||
        normalizedTarget.startsWith(`${normalized}\\`) ||
        normalizedTarget.startsWith(`${normalized}/`)) &&
      (!match || project.length > match.length)
    ) {
      match = project;
    }
  }
  return match;
}

function sameSwarmTabList(left: readonly SwarmSummary[] | undefined, right: readonly SwarmSummary[] | undefined): boolean {
  if (left === right) return true;
  const a = left ?? [];
  const b = right ?? [];
  if (a.length !== b.length) return false;
  for (let index = 0; index < a.length; index++) {
    const itemA = a[index]!;
    const itemB = b[index]!;
    if (
      itemA.id !== itemB.id
      || itemA.title !== itemB.title
      || itemA.status !== itemB.status
      || itemA.workspace !== itemB.workspace
      || itemA.workingCount !== itemB.workingCount
      || itemA.waitingCount !== itemB.waitingCount
    ) {
      return false;
    }
  }
  return true;
}

function TopbarActionsSlot({ container }: { container: HTMLDivElement | null | undefined }) {
  const slot = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const host = slot.current;
    if (!host || !container) return;
    host.appendChild(container);
    return () => {
      if (container.parentNode === host) container.remove();
    };
  }, [container]);
  return <div className="workspace-topbar-actions-slot" ref={slot} />;
}

function arraysEqual(left: readonly string[], right: readonly string[]): boolean {
  if (left === right) return true;
  if (left.length !== right.length) return false;
  for (let index = 0; index < left.length; index++) {
    if (left[index] !== right[index]) return false;
  }
  return true;
}

function sameTabSession(left: SessionInfo | undefined, right: SessionInfo | undefined): boolean {
  if (left === right) return true;
  if (!left || !right) return false;
  return left.id === right.id
    && left.title === right.title
    && left.displayTitle === right.displayTitle
    && left.status === right.status
    && left.kind === right.kind
    && left.agent === right.agent
    && left.model === right.model
    && left.accountId === right.accountId
    && left.cwd === right.cwd
    && left.pendingPermissions === right.pendingPermissions
    && left.pendingQuestions === right.pendingQuestions
    && left.busySince === right.busySince
    && left.archived === right.archived
    && left.agentControls?.currentModel === right.agentControls?.currentModel;
}

function workspaceTabsEqual(previous: WorkspaceTabsProps, next: WorkspaceTabsProps): boolean {
  if (previous === next) return true;
  if (
    previous.activeId !== next.activeId
    || previous.activeSwarmId !== next.activeSwarmId
    || previous.botBusy !== next.botBusy
    || previous.actionsContainer !== next.actionsContainer
    || !sameTabSession(previous.botSession, next.botSession)
    || !sameSwarmTabList(previous.swarms, next.swarms)
    || previous.onSelectBot !== next.onSelectBot
    || previous.onSelectSwarm !== next.onSelectSwarm
    || previous.onCloseSwarm !== next.onCloseSwarm
    || previous.onActivate !== next.onActivate
    || previous.onClose !== next.onClose
    || previous.onTogglePin !== next.onTogglePin
    || previous.onReorder !== next.onReorder
    || previous.onNewSession !== next.onNewSession
    || previous.onNewSwarm !== next.onNewSwarm
    || !arraysEqual(previous.openIds, next.openIds)
    || !arraysEqual(previous.snapshot.projects, next.snapshot.projects)
    || !arraysEqual(previous.snapshot.unreadSessionIds, next.snapshot.unreadSessionIds)
    || !arraysEqual(previous.snapshot.pinnedSessionIds, next.snapshot.pinnedSessionIds)
  ) {
    return false;
  }
  const trackedIds = new Set(next.openIds);
  if (next.activeId) trackedIds.add(next.activeId);
  if (trackedIds.size === 0) return true;
  const previousById = new Map<string, SessionInfo>();
  for (const session of previous.snapshot.daemon.sessions) {
    if (trackedIds.has(session.id)) previousById.set(session.id, session);
  }
  const nextById = new Map<string, SessionInfo>();
  for (const session of next.snapshot.daemon.sessions) {
    if (trackedIds.has(session.id)) nextById.set(session.id, session);
  }
  if (previousById.size !== nextById.size) return false;
  for (const [id, session] of nextById) {
    if (!sameTabSession(previousById.get(id), session)) return false;
  }
  return true;
}

export const WorkspaceTabs = memo(function WorkspaceTabs({ snapshot, openIds, activeId, botSession, botBusy = false, actionsContainer, swarms, activeSwarmId, onSelectBot, onSelectSwarm, onCloseSwarm, onActivate, onClose, onTogglePin, onReorder, onNewSession, onNewSwarm }: WorkspaceTabsProps) {
  const { t } = useLocale();
  const sessions = useMemo(
    () => new Map(snapshot.daemon.sessions.map((session) => [session.id, session])),
    [snapshot.daemon.sessions],
  );
  const allIds = openIds.filter((id) => {
    const candidate = sessions.get(id);
    return Boolean(candidate && id !== botSession?.id && !isProsperoBotSession(candidate));
  });
  const activeSession = activeId ? sessions.get(activeId) : undefined;
  const activeSwarm = activeSwarmId ? swarms?.find((item) => item.id === activeSwarmId) : undefined;
  const isBotActive = Boolean(!activeSwarmId && botSession && activeId === botSession.id);
  const botModelRaw = botSession?.agentControls?.currentModel ?? botSession?.model ?? "gpt-6-astra";
  const botBadgeLabel = botModelRaw === "gpt-6-astra" ? "Astra" : (botModelRaw.split("/").at(-1) ?? botModelRaw);
  const activeWorkspace = activeSwarm
    ? (projectForPath(snapshot.projects, activeSwarm.workspace) ?? activeSwarm.workspace)
    : activeSession && !isBotActive
      ? (projectForSession(snapshot.projects, activeSession) ?? activeSession.cwd)
      : undefined;
  const workspaceScopedIds = activeWorkspace
    ? allIds.filter((id) => {
        const candidate = sessions.get(id);
        return candidate && (projectForSession(snapshot.projects, candidate) ?? candidate.cwd) === activeWorkspace;
      })
    : allIds;
  const ids = workspaceScopedIds.length > 0 ? workspaceScopedIds : allIds;
  const visibleSwarms = useMemo(() => {
    const list = (swarms ?? []).filter((item) => item.status === "active" || item.id === activeSwarmId);
    if (!activeWorkspace) return list;
    const scoped = list.filter((item) => {
      const root = projectForPath(snapshot.projects, item.workspace) ?? item.workspace;
      return root === activeWorkspace || item.id === activeSwarmId;
    });
    return scoped.length > 0 ? scoped : list;
  }, [activeSwarmId, activeWorkspace, snapshot.projects, swarms]);
  const labels = useMemo(
    () => sessionTabLabels(ids.map((id) => sessions.get(id)!).filter(Boolean)),
    [ids, sessions],
  );
  return <div className="workspace-topbar">
    <TabStrip className="topbar-workspace-tabs" listClassName="workspace-tabs" label={t("打开的会话", "Open sessions")} items={ids.map(id => ({ id, label: `${labels.get(id)} · ${sessionStatusLabel(sessions.get(id)!, snapshot.unreadSessionIds.includes(id), t)} — ${sessions.get(id)!.cwd}`, onSelect: () => onActivate(id), onClose: () => onClose(id) }))} activeId={activeSwarmId ? undefined : activeId} onReorder={onReorder}>
    {onSelectBot && (
      <button
        type="button"
        data-testid="workspace-bot-tab"
        data-liquid-glass="tab"
        role="tab"
        aria-controls="workspace-session-panel"
        aria-selected={isBotActive}
        disabled={botBusy}
        className={cn("workspace-tab workspace-bot-tab", isBotActive && "is-active")}
        title={`${t("主会话 · Prospero Bot", "Master Session · Prospero Bot")} (${botSession?.agent ?? "codex"} · ${botModelRaw} · Chat UI)`}
        onClick={onSelectBot}
      >
        {botBusy ? <Spinner className="size-3.5 shrink-0" /> : <Bot className="size-3.5 shrink-0" aria-hidden="true" />}
        <span className="truncate font-medium">{t("主会话", "Master")}</span>
        <span className="workspace-bot-tab-badge">{botBadgeLabel}</span>
        {botSession && (
          <StatusMark
            status={botSession.status}
            unread={snapshot.unreadSessionIds.includes(botSession.id)}
            pendingPermissions={botSession.pendingPermissions}
            pendingQuestions={botSession.pendingQuestions}
            busySince={botSession.busySince}
          />
        )}
      </button>
    )}
    {ids.map((id, index) => {
      const session = sessions.get(id)!;
      const pinned = snapshot.pinnedSessionIds.includes(id);
      const unread = snapshot.unreadSessionIds.includes(id);
      const label = labels.get(id)!;
      const fullLabel = `${sessionLabel(session)}\n${session.cwd}`;
      const isTabActive = !activeSwarmId && id === activeId;
      return <div key={id} data-tab-id={id} data-liquid-glass="tab" className={cn("workspace-tab", isTabActive && "is-active")}>
        <button type="button" data-tab-handle data-slot="workspace-tab-main" className="workspace-tab-main" id={`workspace-tab-${id}`} role="tab" aria-controls="workspace-session-panel" aria-selected={isTabActive} tabIndex={isTabActive || (!activeId && !activeSwarmId && index === 0) ? 0 : -1} title={fullLabel} onClick={() => onActivate(id)} onAuxClick={event => { if (event.button === 1) { event.preventDefault(); onClose(id); } }}><SessionAgentIcon agent={session.agent} unread={unread} /><span className="truncate">{label}</span><StatusMark status={session.status} unread={unread} pendingPermissions={session.pendingPermissions} pendingQuestions={session.pendingQuestions} busySince={session.busySince} /></button>
        <button type="button" data-slot="workspace-tab-pin" data-testid="workspace-tab-pin" className={cn("workspace-tab-action", pinned && "is-pinned")} aria-pressed={pinned} aria-label={pinned ? t(`取消置顶 ${label}`, `Unpin ${label}`) : t(`置顶 ${label}`, `Pin ${label}`)} onPointerDown={event => event.stopPropagation()} onClick={event => { event.preventDefault(); event.stopPropagation(); onTogglePin(id); }}><Pin aria-hidden="true" /></button>
        <button type="button" data-slot="workspace-tab-close" data-testid="workspace-tab-close" className="workspace-tab-action" aria-label={t(`关闭 ${label}`, `Close ${label}`)} onPointerDown={event => event.stopPropagation()} onClick={event => { event.preventDefault(); event.stopPropagation(); onClose(id); }}><X aria-hidden="true" /></button>
      </div>;
    })}
    {onSelectSwarm && visibleSwarms.map((item) => {
      const isSwarmActive = item.id === activeSwarmId;
      return (
        <div
          key={`swarm:${item.id}`}
          data-testid={`workspace-swarm-tab-${item.id}`}
          data-liquid-glass="tab"
          className={cn("workspace-tab workspace-swarm-tab", isSwarmActive && "is-active")}
        >
          <button
            type="button"
            className="workspace-tab-main"
            role="tab"
            aria-controls="workspace-swarm-panel"
            aria-selected={isSwarmActive}
            title={`${item.title} · Swarm (${item.workspace})`}
            onClick={() => onSelectSwarm(item.id)}
          >
            <Boxes className="size-3.5 shrink-0" aria-hidden="true" />
            <span className="truncate">{item.title}</span>
            <span className="workspace-swarm-tab-counts" aria-hidden="true">
              <span
                className="workspace-swarm-tab-dot"
                data-state={item.workingCount > 0 ? "working" : "waiting"}
              />
              {item.workingCount > 0 ? item.workingCount : item.waitingCount}
            </span>
          </button>
          {onCloseSwarm && (
            <button
              type="button"
              data-slot="workspace-tab-close"
              className="workspace-tab-action"
              aria-label={t(`收起 Swarm ${item.title}`, `Close Swarm tab ${item.title}`)}
              onPointerDown={(event) => event.stopPropagation()}
              onClick={(event) => {
                event.preventDefault();
                event.stopPropagation();
                onCloseSwarm(item.id);
              }}
            >
              <X aria-hidden="true" />
            </button>
          )}
        </div>
      );
    })}
    {onNewSession && (
      <button
        type="button"
        className="workspace-tab-new"
        aria-label={t("新建会话标签页", "New session tab")}
        title={t("在当前工作区新建会话 (⌘N)", "New session in current workspace (⌘N)")}
        onClick={() => onNewSession(activeWorkspace ?? activeSession?.cwd)}
      >
        <Plus aria-hidden="true" />
      </button>
    )}
    {onNewSwarm && (
      <button
        type="button"
        data-testid="workspace-tab-new-swarm"
        className="workspace-tab-new workspace-tab-new-swarm"
        aria-label={t("在当前工作区新建 Swarm", "New Swarm in workspace")}
        title={t("在当前工作区新建 Swarm (/swarm)", "New Swarm in workspace (/swarm)")}
        onClick={() => onNewSwarm(activeWorkspace ?? activeSession?.cwd)}
      >
        <Boxes aria-hidden="true" />
      </button>
    )}
    </TabStrip>
    {actionsContainer && <TopbarActionsSlot container={actionsContainer} />}
  </div>;
}, workspaceTabsEqual);
