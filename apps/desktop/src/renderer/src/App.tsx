import { isSessionEndedStatus, needsNativeBinding } from "../../shared/session-state";
import { chatBranchDisabledReason } from "./workspace/chat-branch";
import { scheduleDeferredRequest } from "./deferred-request";
import { attentionSummary, pendingRequests } from "./attention/attention-state";
import { WindowsTitlebar } from "./app-shell/WindowsTitlebar";
import { notify } from "./notifications/notifications";
import { useNavigationHistory } from "./app-shell/use-navigation-history";
import { ProjectToolsProvider } from "./project-tools/ProjectToolsHost";
import {
  Fragment,
  lazy,
  memo,
  Suspense,
  useCallback,
  useDeferredValue,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ComponentType,
  type ReactNode,
} from "react";
import {
  Activity,
  GitBranch,
  Monitor,
  Archive,
  ArchiveRestore,
  ArrowDownAZ,
  BookOpen,
  Bot,
  Boxes,
  ChevronRight,
  CircleAlert,
  CircleStop,
  Clock3,
  Copy,
  Folder,
  FolderKanban,
  FolderOpen,
  FolderPlus,
  ListChecks,
  LoaderCircle,
  Mail,
  MessageSquare,
  Minimize2,
  MoreHorizontal,
  Pencil,
  Pin,
  PinOff,
  Plus,
  RefreshCw,
  Search,
  Settings,
  Smartphone,
  SquareTerminal,
  Trash2,
  WifiOff,
  X,
} from "lucide-react";
import type {
  DesktopSnapshot,
  PublicBot,
  SessionCreateInput,
  SessionInfo,
  SessionPage,
  SwarmSummary,
  UsageAccount,
  RemoteWorkspace,
} from "../../shared/types";
import { AgentLogo } from "./AgentLogo";
import { LaunchModelFields, useLaunchModels } from "./workspace/LaunchModelFields";
import {
  getCachedAccountUsage,
  loadAccountUsage,
  prefetchAccountUsage,
} from "./account-usage-cache";
import { isMissingSessionError, reportError, shortPath, text } from "./state";
import { useLocale } from "./locale";
import { uiFontFamilyWithFallbacks } from "../../shared/terminal-typography";
import {
  EXPANDED_PROJECTS_STORAGE_KEY,
  SIDEBAR_COLLAPSE_WIDTH,
  SIDEBAR_EXPAND_WIDTH,
  SIDEBAR_SESSION_PREVIEW_LIMIT,
  adaptiveSidebarOpen,
  filterSessionsByQuery,
  matchesDesktopShortcut,
  matchesFocusShortcut,
  mostRelevantProject,
  nextSidebarSessionLimit,
  parseExpandedProjects,
  projectForSession,
  restoredSessionIds,
  sidebarProjectSessions,
  sessionRestoreRetryDelay,
  sortSidebarSessions,
  upsertHydratedSession,
  validOpenSessionIds,
} from "./workspace-sidebar-state";
import {
  groupManagedWorkspaces,
  managedWorkspaceActivity,
  managedWorkspaceParent,
  type ManagedWorkspaceGroup,
} from "./managed-workspaces";
import {
  defaultSessionLaunchAccountId,
  sessionLaunchProject,
  duplicateSessionAccountState,
  sessionLaunchAccounts,
  sessionLaunchRequiresStructured,
  sessionLaunchWorkspaces,
} from "../../shared/session-launch-options";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Avatar, AvatarFallback } from "@/components/ui/avatar";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuGroup,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuSeparator,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  ContextMenu,
  ContextMenuContent,
  ContextMenuGroup,
  ContextMenuItem,
  ContextMenuLabel,
  ContextMenuSeparator,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import {
  Empty,
  EmptyContent,
  EmptyDescription,
  EmptyHeader,
  EmptyMedia,
  EmptyTitle,
} from "@/components/ui/empty";
import {
  Field,
  FieldDescription,
  FieldGroup,
  FieldLabel,
} from "@/components/ui/field";
import { Input } from "@/components/ui/input";
import {
  HoverCard,
  HoverCardContent,
  HoverCardTrigger,
} from "@/components/ui/hover-card";
import {
  InputGroup,
  InputGroupAddon,
  InputGroupInput,
} from "@/components/ui/input-group";
import {
  NativeSelect,
  NativeSelectOptGroup,
  NativeSelectOption,
} from "@/components/ui/native-select";
import { Progress } from "@/components/ui/progress";
import {
  Sidebar,
  SidebarContent,
  SidebarFooter,
  SidebarGroup,
  SidebarGroupContent,
  SidebarGroupLabel,
  SidebarGroupAction,
  SidebarHeader,
  SidebarInset,
  SidebarMenu,
  SidebarMenuAction,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarMenuSub,
  SidebarMenuSubButton,
  SidebarMenuSubItem,
  SidebarProvider,
  SidebarRail,
  SidebarSeparator,
  SidebarTrigger,
  useSidebar,
} from "@/components/ui/sidebar";
import { Spinner } from "@/components/ui/spinner";
import { Tabs, TabsList, TabsTrigger, TabsContent } from "@/components/ui/tabs";
import { TooltipProvider } from "@/components/ui/tooltip";
import { cn } from "@/lib/utils";
import "./styles.css";
import "./workspace/workspace.css";
import "./bots/bots.css";
import "./swarm/swarm.css";
import { useBots, runBotAction } from "./bots/use-bots";
import { useSwarms, runSwarmAction } from "./swarm/use-swarms";
import { rememberedLaunchAgent, rememberedLaunchKind, rememberLaunch } from "./workspace/session-launch-preferences";
import { RemoteWorkspaceList } from "./remote-workspaces/RemoteWorkspaceList";
import { useRemoteWorkspaces } from "./remote-workspaces/use-remote-workspaces";
import { useModelSources, runModelSourceAction } from "./model-sources/use-model-sources";
import { defaultSourceSelection, rememberSourceSelection, rememberedSourceSelection, selectedSourceRoute, type SourceRuntimeAgent, type SourceSelection } from "./model-sources/source-state";
import { sessionLabel, sidebarSessionLabel, SessionAgentIcon, StatusMark, PROSPERO_BOT_SESSION_STORAGE_KEY, PROSPERO_BOT_TITLE, isProsperoBotSession } from "./workspace/session-presentation";
import { useSessionUnread } from "./workspace/use-session-unread";

/** Host platform is static and controls native menu labels and shortcuts. */
const isMac = window.prospero.platform === "darwin";
const SIDEBAR_OPEN_STORAGE_KEY = "prospero.sidebarOpen";
const SIDEBAR_PROJECT_PREVIEW_LIMIT = 24;
const SIDEBAR_PROJECT_PAGE_SIZE = 24;
const SIDEBAR_PINNED_PREVIEW_LIMIT = 24;
const SIDEBAR_SEARCH_PAGE_SIZE = 60;
const SIDEBAR_SEARCH_VISIBLE_LIMIT = 120;
const HYDRATED_SESSION_CACHE_LIMIT = 120;
const COMMAND_RESULT_LIMIT = 60;
const SEARCH_QUERY_MAX_LENGTH = 500;
const OPEN_SESSIONS_STORAGE_KEY = "prospero.openSessions";
const ACTIVE_SESSION_STORAGE_KEY = "prospero.activeSession";
const ACTIVE_VIEW_STORAGE_KEY = "prospero.activeView";
const SHELL_MODE_STORAGE_KEY = "prospero.shellMode";
const FOCUS_STORAGE_KEY = "prospero.workspaceFocus";

type ShellMode = "workspace" | "bots";

function readStoredShellMode(): ShellMode {
  try {
    const stored = localStorage.getItem(SHELL_MODE_STORAGE_KEY);
    if (stored === "bots") return "bots";
    return "workspace";
  } catch {
    return "workspace";
  }
}

function consumeSidebarAction(event: { preventDefault(): void; stopPropagation(): void }): void {
  event.preventDefault();
  event.stopPropagation();
}

function readSidebarOpenPreference(): boolean | undefined {
  try {
    const value = localStorage.getItem(SIDEBAR_OPEN_STORAGE_KEY);
    return value === "true" ? true : value === "false" ? false : undefined;
  } catch {
    return undefined;
  }
}

const WorkspacePane = lazy(() =>
  import("./workspace/WorkspacePane").then((module) => ({
    default: module.WorkspacePane,
  })),
);
const WorkspaceTabs = lazy(() =>
  import("./app-shell/WorkspaceTabs").then((module) => ({
    default: module.WorkspaceTabs,
  })),
);
const NativeSessionBindingDialog = lazy(() =>
  import("./NativeSessionBindingDialog").then((module) => ({
    default: module.NativeSessionBindingDialog,
  })),
);
const ArchivedChatsDialog = lazy(() =>
  import("./ArchivedChatsDialog").then((module) => ({
    default: module.ArchivedChatsDialog,
  })),
);
const WorkspaceHistory = lazy(() =>
  import("./WorkspaceHistory").then((module) => ({
    default: module.WorkspaceHistory,
  })),
);
const WorkspacePicker = lazy(() =>
  import("./remote-workspaces/AddWorkspaceDialog").then((module) => ({
    default: module.WorkspacePicker,
  })),
);
const SourceSelector = lazy(() =>
  import("./model-sources/SourceSelector").then((module) => ({
    default: module.SourceSelector,
  })),
);
const AccountsPane = lazy(() =>
  import("./accounts/AccountsPane").then((module) => ({
    default: module.AccountsPane,
  })),
);
const RemoteHostsPane = lazy(() => import("./RemoteHostsPane"));
const RemoteWorkspacePane = lazy(() => import("./remote-workspaces/RemoteWorkspacePane").then(module => ({ default: module.RemoteWorkspacePane })));
const DevicesPane = lazy(() =>
  import("./ManagementPanes").then((module) => ({
    default: module.DevicesPane,
  })),
);
const LogsPane = lazy(() =>
  import("./ManagementPanes").then((module) => ({ default: module.LogsPane })),
);
const SettingsPane = lazy(() =>
  import("./settings/SettingsPane").then((module) => ({
    default: module.SettingsPane,
  })),
);
const SkillsPane = lazy(() =>
  import("./SkillsPane").then((module) => ({ default: module.SkillsPane })),
);
const BotsModePane = lazy(() =>
  import("./bots/BotsModePane").then((module) => ({
    default: module.BotsModePane,
  })),
);
const SwarmModePane = lazy(() =>
  import("./swarm/SwarmModePane").then((module) => ({
    default: module.SwarmModePane,
  })),
);
const NewSwarmDialog = lazy(() =>
  import("./swarm/NewSwarmDialog").then((module) => ({
    default: module.NewSwarmDialog,
  })),
);
import type { BotEditorSection } from "./bots/BotEditorDialog";

const BotEditorDialog = lazy(() =>
  import("./bots/BotEditorDialog").then((module) => ({
    default: module.BotEditorDialog,
  })),
);

type View =
  | "remote"
  | "mobile"
  | "workspaces"
  | "providers"
  | "skills"
  | "diagnostics"
  | "settings";
const views = new Set<View>([
  "remote",
  "mobile",
  "workspaces",
  "providers",
  "skills",
  "diagnostics",
  "settings",
]);

function readStoredView(): View {
  try {
    const value = localStorage.getItem(ACTIVE_VIEW_STORAGE_KEY) as string | null;
    if (!value || ["overview", "inbox", "files", "search", "git", "runs"].includes(value)) return "workspaces";
    return views.has(value as View) ? (value as View) : "workspaces";
  } catch {
    return "workspaces";
  }
}

function readStoredActiveSession(): string | undefined {
  try {
    return localStorage.getItem(ACTIVE_SESSION_STORAGE_KEY) || undefined;
  } catch {
    return undefined;
  }
}
type NavItem = { id: View; label: string; icon: ComponentType };

const resourceNav: NavItem[] = [
  { id: "remote", label: "Remote computers", icon: Monitor },
  { id: "mobile", label: "Mobile", icon: Smartphone },
  { id: "providers", label: "Agents", icon: Boxes },
  { id: "skills", label: "Skills", icon: BookOpen },
  { id: "diagnostics", label: "Diagnostics", icon: Activity },
];

function getViewCopy(
  view: View,
  t: (zh: string, en: string) => string,
): { title: string; description: string } {
  return (
    {
      remote: {
        title: t("远程电脑", "Remote computers"),
        description: t("通过局域网或中继控制其他电脑的 Shell", "Control another computer’s Shell over LAN or relay"),
      },
      mobile: {
        title: t("移动端", "Mobile"),
        description: t("配对手机并管理远程访问权限", "Pair phones and manage remote access permissions"),
      },
      workspaces: {
        title: t("工作台", "Workspaces"),
        description: t(
          "项目、会话与持久工作上下文",
          "Projects, sessions, and persistent work context",
        ),
      },
      providers: {
        title: t("账号与模型源", "Accounts & model sources"),
        description: t(
          "官方订阅登录态与第三方 API 模型源",
          "Official subscriptions and third-party API model sources",
        ),
      },
      skills: {
        title: t("技能", "Skills"),
        description: t(
          "发现并管理工作区可用的技能",
          "Discover and manage skills available to each workspace",
        ),
      },
      diagnostics: {
        title: t("诊断", "Diagnostics"),
        description: t(
          "结构化日志与运行诊断",
          "Structured logs and runtime diagnostics",
        ),
      },
      settings: {
        title: t("设置", "Settings"),
        description: t(
          "桌面行为、安全与终端偏好",
          "Desktop behavior, security, and terminal preferences",
        ),
      },
    } as Record<View, { title: string; description: string }>
  )[view];
}

function navLabel(view: View, t: (zh: string, en: string) => string): string {
  return getViewCopy(view, t).title;
}

type SidebarSessionHandlers = {
  onOpenSession: (id: string, session?: SessionInfo) => void;
  onTogglePin: (id: string) => void;
  onRenameSession: (id: string) => void;
  onDuplicateSession: (session: SessionInfo) => void;
  onForkSession: (session: SessionInfo) => void;
  onSetUnread: (id: string, unread: boolean) => void;
  onToggleArchive: (id: string, session?: SessionInfo) => void;
};

type PinnedSessionRowProps = SidebarSessionHandlers & {
  session: SessionInfo;
  active: boolean;
  unread: boolean;
};

const PinnedSessionRow = memo(function PinnedSessionRow(props: PinnedSessionRowProps) {
  return <WorkspaceSessionRow {...props} pinned archived={false} pinnedArea />;
}, sidebarSessionRowEqual);

type WorkspaceSessionRowProps = SidebarSessionHandlers & {
  session: SessionInfo;
  active: boolean;
  unread: boolean;
  pinned: boolean;
  archived: boolean;
  pinnedArea?: boolean;
};

/**
 * Individual session rows are intentionally memoized.  Snapshot transport may
 * refresh an unrelated daemon field every second; preserving these DOM nodes
 * avoids re-running all menu/context-menu work for every visible session.
 */
const WorkspaceSessionRow = memo(function WorkspaceSessionRow({
  session,
  active,
  unread,
  pinned,
  archived,
  pinnedArea = false,
  onOpenSession,
  onTogglePin,
  onRenameSession,
  onDuplicateSession,
  onForkSession,
  onSetUnread,
  onToggleArchive,
}: WorkspaceSessionRowProps) {
  const { t } = useLocale();
  const Row = pinnedArea ? SidebarMenuItem : SidebarMenuSubItem;
  const branchReason = chatBranchDisabledReason(session);
  const branchExplanation = branchReason === "agent" ? t("仅支持 Codex 和 Claude", "Only Codex and Claude are supported")
    : branchReason === "kind" ? t("此会话类型暂不支持分支", "This session type cannot be branched")
    : branchReason === "workspace" ? t("会话缺少工作目录", "The session has no working directory")
    : branchReason === "turn" ? t("请等待当前轮次结束", "Wait for the current turn to finish")
    : session.kind === "pty" ? t("在新终端选择原生聊天，创建独立历史分支", "Select a native chat in a new terminal to fork its history")
    : undefined;
  return (
    <Row className={cn("workspace-session-item", pinnedArea && "workspace-pinned-item")}>
      <ContextMenu>
        <ContextMenuTrigger
          render={
            <SidebarMenuSubButton
              render={<button type="button" />}
              className="workspace-session-link"
              isActive={active}
              aria-current={active ? "page" : undefined}
              title={sessionLabel(session)}
              onClick={() => onOpenSession(session.id, session)}
            />
          }
        >
          <SessionAgentIcon agent={session.agent} />
          <span className="workspace-session-copy">
            <strong>{pinnedArea ? sessionLabel(session) : sidebarSessionLabel(session)}</strong>
          </span>
          <StatusMark status={session.status} unread={unread} pendingPermissions={session.pendingPermissions} pendingQuestions={session.pendingQuestions} busySince={session.busySince} />
        </ContextMenuTrigger>
        <ContextMenuContent>
          <ContextMenuGroup>
            <ContextMenuLabel>{sessionLabel(session)}</ContextMenuLabel>
            <ContextMenuItem onClick={() => onSetUnread(session.id, !unread)}>
              <Mail />
              {unread
                ? t("标记为已读", "Mark as read")
                : t("标记为未读", "Mark as unread")}
            </ContextMenuItem>
            <ContextMenuItem onClick={() => onRenameSession(session.id)}>
              <Pencil />
              {t("编辑名称", "Rename")}
            </ContextMenuItem>
            <ContextMenuItem disabled={Boolean(branchReason)} title={branchExplanation} onClick={() => onForkSession(session)}>
              <GitBranch />{session.kind === "pty" ? t("选择聊天并创建分支…", "Select chat to branch…") : t("创建聊天分支", "Branch chat")}
            </ContextMenuItem>
            {branchExplanation && <p className="max-w-72 px-2 pb-2 text-xs text-muted-foreground">{branchExplanation}</p>}
            <ContextMenuItem onClick={() => onDuplicateSession(session)}>
              <Copy />
              {t("复制会话配置", "Copy session configuration")}
            </ContextMenuItem>
          </ContextMenuGroup>
          <ContextMenuSeparator />
          <ContextMenuGroup>
            <ContextMenuItem onClick={() => onTogglePin(session.id)}>
              {pinned ? <PinOff /> : <Pin />}
              {pinned ? t("取消置顶", "Unpin") : t("置顶", "Pin")}
            </ContextMenuItem>
            <ContextMenuItem onClick={() => onToggleArchive(session.id, session)}>
              {archived ? <ArchiveRestore /> : <Archive />}
              {archived ? t("恢复会话", "Resume session") : t("归档会话", "Archive session")}
            </ContextMenuItem>
            <ContextMenuItem
              onClick={() => void window.prospero.revealPath(session.cwd)}
            >
              <FolderOpen />
              {isMac
                ? t("在访达中显示", "Reveal in Finder")
                : t("在资源管理器中打开", "Open in Explorer")}
            </ContextMenuItem>
          </ContextMenuGroup>
          {["running", "starting", "waiting_input", "waiting_approval"].includes(session.status) && (
            <>
              <ContextMenuSeparator />
              <ContextMenuGroup>
                <ContextMenuItem onClick={() => void window.prospero.interruptSession(session.id)}>
                  <CircleStop />
                  {t("停止本轮", "Stop current turn")}
                </ContextMenuItem>
              </ContextMenuGroup>
            </>
          )}
        </ContextMenuContent>
      </ContextMenu>
      <button
        type="button"
        data-slot="workspace-session-pin"
        data-testid="workspace-session-pin"
        className={cn("workspace-session-pin", pinnedArea && "session-pin-action", pinned && "is-pinned")}
        aria-pressed={pinned}
        aria-label={
          pinned
            ? t(
                `取消置顶 ${sessionLabel(session)}`,
                `Unpin ${sessionLabel(session)}`,
              )
            : t(`置顶 ${sessionLabel(session)}`, `Pin ${sessionLabel(session)}`)
        }
        title={pinned ? t("取消置顶", "Unpin") : t("置顶", "Pin")}
        onPointerDown={(event) => event.stopPropagation()}
        onClick={(event) => {
          consumeSidebarAction(event);
          onTogglePin(session.id);
        }}
      >
        <Pin aria-hidden="true" />
      </button>
      <button type="button" data-slot="workspace-session-archive" className="workspace-session-archive"
        aria-label={archived ? t(`恢复 ${sessionLabel(session)}`, `Restore ${sessionLabel(session)}`) : t(`归档 ${sessionLabel(session)}`, `Archive ${sessionLabel(session)}`)}
        title={archived ? t("恢复聊天", "Restore chat") : t("归档聊天", "Archive chat")}
        onPointerDown={event => event.stopPropagation()}
        onClick={event => { consumeSidebarAction(event); onToggleArchive(session.id, session); }}>
        {archived ? <ArchiveRestore aria-hidden="true" /> : <Archive aria-hidden="true" />}
      </button>
    </Row>
  );
}, sidebarSessionRowEqual);

function sidebarSessionRowEqual(
  previous: Readonly<PinnedSessionRowProps | WorkspaceSessionRowProps>,
  next: Readonly<PinnedSessionRowProps | WorkspaceSessionRowProps>,
): boolean {
  const left = previous.session;
  const right = next.session;
  if (
    left.id !== right.id ||
    left.agent !== right.agent ||
    left.kind !== right.kind ||
    left.historyMode !== right.historyMode ||
    left.archived !== right.archived ||
    left.nativeSession?.state !== right.nativeSession?.state ||
    left.nativeSession?.nativeId !== right.nativeSession?.nativeId ||
    left.nativeSession?.managed !== right.nativeSession?.managed ||
    left.title !== right.title ||
    left.displayTitle !== right.displayTitle ||
    sessionLabel(left) !== sessionLabel(right) ||
    sidebarSessionLabel(left) !== sidebarSessionLabel(right) ||
    left.cwd !== right.cwd ||
    left.status !== right.status ||
    left.createdAt !== right.createdAt ||
    left.pendingPermissions !== right.pendingPermissions ||
    left.pendingQuestions !== right.pendingQuestions
  )
    return false;

  if (
    "active" in previous &&
    "active" in next &&
    previous.active !== next.active
  )
    return false;

  if (previous.unread !== next.unread) return false;
  if ("pinned" in previous && "pinned" in next) {
    if (
      previous.pinned !== next.pinned ||
      previous.archived !== next.archived
    )
      return false;
  }

  return (
    previous.onOpenSession === next.onOpenSession &&
    previous.onTogglePin === next.onTogglePin &&
    previous.onToggleArchive === next.onToggleArchive &&
    (!("onRenameSession" in previous) ||
      ("onRenameSession" in next &&
        previous.onRenameSession === next.onRenameSession &&
        previous.onDuplicateSession === next.onDuplicateSession &&
        previous.onForkSession === next.onForkSession &&
        previous.onSetUnread === next.onSetUnread &&
        previous.onToggleArchive === next.onToggleArchive))
  );
}

function DaemonAgentsCard({
  snapshot,
  usage,
  loading,
}: {
  snapshot: DesktopSnapshot;
  usage: UsageAccount[];
  loading: boolean;
}) {
  const { t, status } = useLocale();
  const online = snapshot.daemon.sessions.filter((session) => !isSessionEndedStatus(session.status));
  const agents = [...new Set(online.map((session) => session.agent))];
  return (
    <Card size="sm" className="border-0 bg-transparent shadow-none ring-0">
      <CardHeader>
        <CardTitle>{t("在线 Agent", "Online agents")}</CardTitle>
        <CardDescription>
          {snapshot.daemon.running
            ? t(`${String(online.length)} 个活跃会话`, `${String(online.length)} active sessions`)
            : t("Daemon 当前离线", "Daemon is offline")}
        </CardDescription>
      </CardHeader>
      <CardContent className="flex flex-col gap-2">
        {agents.map((agent) => {
          const sessions = online.filter((session) => session.agent === agent);
          const accountUsage = usage.find((item) => item.agent === agent && item.available) ?? usage.find((item) => item.agent === agent);
          const window = accountUsage?.windows[0];
          const remaining = window
            ? Math.max(0, Math.round(100 - window.utilization))
            : accountUsage?.spendRemainingPercent !== undefined
              ? Math.max(0, Math.round(accountUsage.spendRemainingPercent))
              : undefined;
          return (
            <div className="daemon-agent-row" key={agent}>
              <Avatar>
                <AvatarFallback><AgentLogo agent={agent} size={16} decorative /></AvatarFallback>
              </Avatar>
              <div className="flex min-w-0 flex-1 flex-col gap-1">
                <div className="flex items-center justify-between gap-2">
                  <strong className="truncate capitalize">{agent}</strong>
                  <Badge variant="outline">{sessions.length}</Badge>
                </div>
                <span className="truncate text-xs text-muted-foreground">
                  {status(sessions[0]?.status ?? "running")} · {remaining !== undefined
                    ? t(`${String(remaining)}% 可用`, `${String(remaining)}% available`)
                    : loading
                      ? t("读取额度中…", "Loading usage…")
                      : accountUsage?.reason ?? t("额度不可用", "Usage unavailable")}
                </span>
                {remaining !== undefined && (
                  <Progress
                    value={remaining}
                    className="h-1"
                    aria-label={t(
                      `${agent} 剩余额度 ${String(remaining)}%`,
                      `${agent} usage remaining: ${String(remaining)}%`,
                    )}
                  />
                )}
              </div>
            </div>
          );
        })}
        {agents.length === 0 && (
          <p className="py-2 text-xs text-muted-foreground">
            {snapshot.daemon.running
              ? t("当前没有在线 Agent。", "No agents are online.")
              : t("启动 Daemon 后会在这里显示 Agent 与额度。", "Start the daemon to see agents and usage here.")}
          </p>
        )}
      </CardContent>
    </Card>
  );
}

function projectForWorkspacePath(projects: readonly string[], targetPath: string): string | undefined {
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

const ShellSidebar = memo(function ShellSidebar({
  snapshot,
  view,
  shellMode = "workspace",
  onShellModeChange,
  swarms = [],
  selectedSwarmId,
  onSelectSwarm,
  onOpenNewSwarm,
  bots = [],
  selectedBotId,
  onSelectBot,
  onNewBotThread,
  onOpenNewBot,
  onEditBot,
  activeId,
  botSession: _botSession,
  botBusy: _botBusy,
  onOpenBotSession: _onOpenBotSession,
  onConfigureBotSession: _onConfigureBotSession,
  onView,
  onOpenSession,
  onNewSession,
  onTogglePin,
  onToggleArchive,
  onRenameProject,
  onRenameSession,
  onDuplicateSession,
  onForkSession,
  onSetUnread,
  onAddWorkspace,
  remoteWorkspaces,
  activeRemoteId,
  onOpenRemote,
  onUpdateRemote,
  onForgetRemote,
  focus,
  onExitFocus,
  remoteError,
  remoteLoading,
  onRetryRemote,
}: {
  snapshot: DesktopSnapshot;
  view: View;
  shellMode?: ShellMode;
  onShellModeChange?: (mode: ShellMode) => void;
  swarms?: SwarmSummary[];
  selectedSwarmId?: string | undefined;
  onSelectSwarm?: (swarmId: string) => void;
  onOpenNewSwarm?: (workspace?: string) => void;
  bots?: PublicBot[];
  selectedBotId?: string | undefined;
  onSelectBot?: (botId: string) => void;
  onNewBotThread?: (botId?: string) => void;
  onOpenNewBot?: () => void;
  onEditBot?: (bot: PublicBot) => void;
  activeId: string | undefined;
  botSession?: SessionInfo | undefined;
  botBusy?: boolean | undefined;
  onOpenBotSession?: (() => void) | undefined;
  onConfigureBotSession?: (() => void) | undefined;
  onView: (view: View) => void;
  onOpenSession: (id: string, session?: SessionInfo) => void;
  onNewSession: (project?: string) => void;
  onTogglePin: (id: string) => void;
  onToggleArchive: (id: string) => void;
  onRenameProject: (path: string) => void;
  onRenameSession: (id: string) => void;
  onDuplicateSession: (session: SessionInfo) => void;
  onForkSession: (session: SessionInfo) => void;
  onSetUnread: (id: string, unread: boolean) => void;
  onAddWorkspace: () => void;
  remoteWorkspaces: RemoteWorkspace[];
  activeRemoteId: string | undefined;
  onOpenRemote: (workspace: RemoteWorkspace, newSession?: boolean) => void;
  onUpdateRemote: (workspace: RemoteWorkspace) => void;
  onForgetRemote: (id: string) => Promise<void>;
  focus: boolean;
  onExitFocus: () => void;
  remoteError: string | undefined;
  remoteLoading: boolean;
  onRetryRemote: () => void;
}) {
  const { language, t, status } = useLocale();
  const { open, isMobile, setOpenMobile } = useSidebar();
  const closeMobileSidebar = useCallback((): void => {
    if (isMobile) setOpenMobile(false);
  }, [isMobile, setOpenMobile]);
  const selectView = useCallback((next: View): void => {
    onView(next);
    closeMobileSidebar();
  }, [closeMobileSidebar, onView]);
  const selectSession = useCallback((id: string, session?: SessionInfo): void => {
    onOpenSession(id, session);
    closeMobileSidebar();
  }, [closeMobileSidebar, onOpenSession]);
  const newSession = useCallback((project?: string): void => {
    onNewSession(project);
    closeMobileSidebar();
  }, [closeMobileSidebar, onNewSession]);
  const chooseProject = useCallback((): void => {
    onAddWorkspace();
    closeMobileSidebar();
  }, [closeMobileSidebar, onAddWorkspace]);
  const [attentionOpen, setAttentionOpen] = useState(true);
  const [swarmsOpen, setSwarmsOpen] = useState(true);
  const [workspaceOpen, setWorkspaceOpen] = useState(true);
  const [archiveOpen, setArchiveOpen] = useState(false);
  const [swarmArchiveOpen, setSwarmArchiveOpen] = useState(false);
  const activeSwarms = useMemo(() => swarms.filter((item) => item.status === "active"), [swarms]);
  const unmappedActiveSwarms = useMemo(
    () =>
      activeSwarms.filter(
        (item) => !projectForWorkspacePath(snapshot.projects, item.workspace),
      ),
    [activeSwarms, snapshot.projects],
  );
  const archivedSwarms = useMemo(() => swarms.filter((item) => item.status !== "active"), [swarms]);
  const hasSidebarSwarmSection = unmappedActiveSwarms.length > 0 || archivedSwarms.length > 0;
  const renderSwarmSidebarItem = (item: SwarmSummary, archived: boolean): ReactNode => {
    const isSelected = view === "workspaces" && selectedSwarmId === item.id;
    const wsName = item.workspace.split(/[\\/]/).filter(Boolean).at(-1) || item.workspace;
    return (
      <SidebarMenuItem key={item.id}>
        <SidebarMenuButton
          size="lg"
          className="swarm-sidebar-button"
          isActive={isSelected}
          tooltip={archived ? `${item.title} · ${item.status}` : `${item.title} · ${item.workspace}`}
          onClick={() => {
            onSelectSwarm?.(item.id);
            closeMobileSidebar();
          }}
        >
          <span className="swarm-sidebar-row">
            <span className="swarm-sidebar-icon" aria-hidden="true">
              {archived ? <Archive className="size-3.5" /> : <Boxes className="size-4" />}
            </span>
            <span className="swarm-sidebar-copy">
              <span className="swarm-sidebar-title-line">
                <span className="truncate font-medium">{item.title}</span>
              </span>
              <span className="swarm-sidebar-meta">
                <span className="truncate">{wsName}</span>
                {archived ? (
                  <span className="text-[10px]">{item.status}</span>
                ) : (
                  <span className="swarm-sidebar-badges">
                    <span className="swarm-sidebar-badge" data-kind={item.workingCount > 0 ? "working" : undefined}>
                      <span className="swarm-sidebar-dot" data-state="working" />
                      {item.workingCount}
                    </span>
                    <span className="swarm-sidebar-badge">
                      <span className="swarm-sidebar-dot" data-state="waiting" />
                      {item.waitingCount}
                    </span>
                  </span>
                )}
              </span>
            </span>
          </span>
        </SidebarMenuButton>
      </SidebarMenuItem>
    );
  };
  const attention = useMemo(() => attentionSummary(snapshot), [snapshot]);
  const managedLayout = useMemo(
    () => groupManagedWorkspaces(snapshot.projects, snapshot.orchestration),
    [snapshot.projects, snapshot.orchestration],
  );
  const [expandedTaskGroups, setExpandedTaskGroups] = useState<Set<string>>(() => new Set());
  const [sessionQuery, setSessionQuery] = useState("");
  const deferredSessionQuery = useDeferredValue(sessionQuery.trim());
  const [searchPage, setSearchPage] = useState<SessionPage>();
  const [searchPageQuery, setSearchPageQuery] = useState("");
  const [searchLoading, setSearchLoading] = useState(false);
  const [searchError, setSearchError] = useState(false);
  const [searchRetry, setSearchRetry] = useState(0);
  const searchGeneration = useRef(0);
  const [searchLimit, setSearchLimit] = useState(SIDEBAR_SEARCH_PAGE_SIZE);
  const [pinnedPage, setPinnedPage] = useState<SessionPage>();
  const [pinnedLoading, setPinnedLoading] = useState(false);
  const pinnedGeneration = useRef(0);
  const [projectLimit, setProjectLimit] = useState(
    SIDEBAR_PROJECT_PREVIEW_LIMIT,
  );
  const [pinnedLimit, setPinnedLimit] = useState(
    SIDEBAR_PINNED_PREVIEW_LIMIT,
  );
  const [daemonUsage, setDaemonUsage] = useState<UsageAccount[]>(getCachedAccountUsage);
  const [daemonUsageLoading, setDaemonUsageLoading] = useState(false);
  const [expandedProjects, setExpandedProjects] = useState<Set<string>>(
    () => {
      let restored: string[] | undefined;
      try {
        restored = parseExpandedProjects(
          localStorage.getItem(EXPANDED_PROJECTS_STORAGE_KEY),
          snapshot.projects,
        );
      } catch {
        // Storage can be unavailable in hardened or ephemeral renderer contexts.
      }
      const fallback = mostRelevantProject(
        managedLayout.projects,
        snapshot.daemon.sessions,
        snapshot.pinnedProjectPaths,
        activeId,
      );
      return new Set(restored ?? (fallback ? [fallback] : []));
    },
  );
  const [sessionLimits, setSessionLimits] = useState<Record<string, number>>(
    {},
  );
  const workspacePaging = snapshot.daemon.capabilities?.includes("session.workspace.page") === true;
  const [workspaceTotals, setWorkspaceTotals] = useState<Record<string, number>>({});
  const updateWorkspaceTotal = useCallback((workspace: string, total: number): void => {
    setWorkspaceTotals(current => current[workspace] === total ? current : Object.fromEntries([...Object.entries(current).filter(([path]) => path !== workspace).slice(-99), [workspace, total]]));
  }, []);
  const knownProjects = useRef(new Set(snapshot.projects));
  const normalizedSessionQuery = deferredSessionQuery.toLocaleLowerCase();
  const handleDaemonCardOpen = (open: boolean): void => {
    if (!open || !snapshot.daemon.running) return;
    setDaemonUsage(getCachedAccountUsage());
    setDaemonUsageLoading(true);
    void loadAccountUsage(false)
      .then(setDaemonUsage)
      .catch(() => setDaemonUsage(getCachedAccountUsage()))
      .finally(() => setDaemonUsageLoading(false));
  };
  useEffect(() => {
    setExpandedProjects((current) => {
      const available = new Set(snapshot.projects);
      const next = new Set(
        [...current].filter((project) => available.has(project)),
      );
      const added = snapshot.projects.filter(
        (project) => !knownProjects.current.has(project) && !managedLayout.byPath.has(project),
      );
      if (added.length > 0) {
        const relevantAdded = mostRelevantProject(
          added,
          snapshot.daemon.sessions,
          snapshot.pinnedProjectPaths,
          activeId,
        );
        if (relevantAdded) next.add(relevantAdded);
      }
      if (
        next.size === current.size &&
        [...next].every((project) => current.has(project))
      )
        return current;
      return next;
    });
    knownProjects.current = new Set(snapshot.projects);
  }, [
    activeId,
    snapshot.daemon.sessions,
    snapshot.pinnedProjectPaths,
    snapshot.projects,
    managedLayout,
  ]);
  useEffect(() => {
    try {
      localStorage.setItem(
        EXPANDED_PROJECTS_STORAGE_KEY,
        JSON.stringify([...expandedProjects]),
      );
    } catch {
      // Expansion is still usable for the lifetime of this renderer.
    }
  }, [expandedProjects]);
  useEffect(() => {
    if (!activeId) return;
    const activeSession = snapshot.daemon.sessions.find(
      (session) => session.id === activeId,
    );
    if (activeSession && isProsperoBotSession(activeSession)) return;
    const activeProject = activeSession
      ? projectForSession(snapshot.projects, activeSession)
      : undefined;
    if (!activeProject) return;
    setExpandedProjects((current) => {
      if (current.has(activeProject)) return current;
      return new Set([...current, activeProject]);
    });
  }, [activeId, snapshot.daemon.sessions, snapshot.projects]);
  const selectedSession = snapshot.daemon.sessions.find((session) => session.id === activeId);
  const activeSessionProject = selectedSession ? projectForSession(snapshot.projects, selectedSession) : undefined;
  const activeTaskGroup = activeSessionProject ? managedLayout.byPath.get(activeSessionProject)?.group : undefined;
  const activeTaskGroupKey = activeTaskGroup?.key;
  const activeTaskParent = activeTaskGroup?.project;
  useEffect(() => {
    if (!activeTaskGroupKey) return;
    setExpandedTaskGroups((current) => current.has(activeTaskGroupKey) ? current : new Set([...current, activeTaskGroupKey]));
    if (activeTaskParent) setExpandedProjects((current) => current.has(activeTaskParent) ? current : new Set([...current, activeTaskParent]));
  }, [activeId, activeTaskGroupKey, activeTaskParent]);
  const sessionsByProject = useMemo(() => {
    const grouped = new Map<string, SessionInfo[]>(
      snapshot.projects.map((project) => [project, []]),
    );
    for (const session of snapshot.daemon.sessions) {
      if (isProsperoBotSession(session)) continue;
      const project = projectForSession(snapshot.projects, session);
      if (project) grouped.get(project)?.push(session);
    }
    for (const [project, sessions] of grouped) {
      grouped.set(
        project,
        sortSidebarSessions(
          sessions,
          activeId,
          snapshot.pinnedSessionIds,
          snapshot.unreadSessionIds,
        ),
      );
    }
    return grouped;
  }, [
    activeId,
    snapshot.daemon.sessions,
    snapshot.pinnedSessionIds,
    snapshot.projects,
    snapshot.unreadSessionIds,
  ]);
  const sessionsById = useMemo(
    () =>
      new Map(
        snapshot.daemon.sessions.map((session) => [session.id, session]),
      ),
    [snapshot.daemon.sessions],
  );
  const pinnedSessionKey = snapshot.pinnedSessionIds.join("\u0000");
  const pinnedSessionRequestIds = useMemo(
    () => snapshot.pinnedSessionIds.slice(0, 100),
    [pinnedSessionKey],
  );
  useEffect(() => {
    const generation = ++pinnedGeneration.current;
    if (snapshot.pinnedSessionIds.length === 0) {
      setPinnedPage(undefined);
      setPinnedLoading(false);
      return;
    }
    let cancelled = false;
    setPinnedPage(undefined);
    setPinnedLoading(true);
    void window.prospero
      .listSessions({
        ids: pinnedSessionRequestIds,
        limit: SIDEBAR_PINNED_PREVIEW_LIMIT,
      })
      .then((page) => {
        if (!cancelled && pinnedGeneration.current === generation) setPinnedPage(page);
      })
      .catch(() => {
        // The bounded live snapshot still provides pinned active/recent rows
        // while the daemon is reconnecting.
        if (!cancelled && pinnedGeneration.current === generation) setPinnedPage(undefined);
      })
      .finally(() => {
        if (!cancelled && pinnedGeneration.current === generation) setPinnedLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [pinnedSessionKey, pinnedSessionRequestIds, snapshot.daemon.metadataRevision]);
  useEffect(() => {
    const generation = ++searchGeneration.current;
    setSearchError(false);
    if (!deferredSessionQuery) {
      setSearchPage(undefined);
      setSearchPageQuery("");
      setSearchLoading(false);
      setSearchLimit(SIDEBAR_SEARCH_PAGE_SIZE);
      return;
    }
    setSearchLimit(SIDEBAR_SEARCH_PAGE_SIZE);
    setSearchLoading(true);
    return scheduleDeferredRequest(
      () => window.prospero.listSessions({ query: deferredSessionQuery, limit: SIDEBAR_SEARCH_PAGE_SIZE }),
      {
        success: (page) => {
          if (searchGeneration.current !== generation) return;
          setSearchPage(page);
          setSearchPageQuery(deferredSessionQuery);
        },
        error: () => {
          if (searchGeneration.current !== generation) return;
          setSearchPage(undefined);
          setSearchPageQuery(deferredSessionQuery);
          setSearchError(true);
        },
        settled: () => { if (searchGeneration.current === generation) setSearchLoading(false); },
      },
    );
  }, [deferredSessionQuery, snapshot.daemon.metadataRevision, searchRetry]);
  const pinned = useMemo(() => {
    const byId = new Map(sessionsById);
    for (const session of pinnedPage?.items ?? []) byId.set(session.id, session);
    return snapshot.pinnedSessionIds
      .map((id) => byId.get(id))
      .filter((session): session is SessionInfo => Boolean(session));
  }, [pinnedPage?.items, sessionsById, snapshot.pinnedSessionIds]);
  const searchSessions = useMemo(() => {
    if (!normalizedSessionQuery) return [];
    const byId = new Map<string, SessionInfo>();
    for (const session of searchPageQuery === deferredSessionQuery
      ? searchPage?.items ?? []
      : []) {
      byId.set(session.id, session);
    }
    // Retain local active/attention sessions immediately while the first
    // history page is in flight. The daemon page will replace duplicates.
    for (const session of filterSessionsByQuery(
      snapshot.daemon.sessions,
      normalizedSessionQuery,
      SIDEBAR_SEARCH_PAGE_SIZE,
    )) {
      byId.set(session.id, session);
    }
    return sortSidebarSessions(
      [...byId.values()],
      activeId,
      snapshot.pinnedSessionIds,
      snapshot.unreadSessionIds,
    );
  }, [
    activeId,
    deferredSessionQuery,
    normalizedSessionQuery,
    searchPage?.items,
    searchPageQuery,
    snapshot.daemon.sessions,
    snapshot.pinnedSessionIds,
    snapshot.unreadSessionIds,
  ]);
  const visibleSearchSessions = searchSessions.slice(0, searchLimit);
  const searchResultTotal =
    searchPageQuery === deferredSessionQuery
      ? searchPage?.total ?? searchSessions.length
      : searchSessions.length;
  const sortedProjects = useMemo(() => {
    const originalIndex = new Map(
      snapshot.projects.map((project, index) => [project, index]),
    );
    const projectName = (project: string): string =>
      snapshot.projectAliases[project.toLocaleLowerCase()] ||
      project.split(/[\\/]/).filter(Boolean).at(-1) ||
      project;
    const latestByProject = new Map<string, number>();
    for (const [project, sessions] of sessionsByProject) {
      const parent = managedWorkspaceParent(managedLayout, project);
      if (!parent) continue;
      const latest = sessions.reduce((value, session) => Math.max(value, session.createdAt ?? 0), 0);
      latestByProject.set(parent, Math.max(latestByProject.get(parent) ?? 0, latest));
    }
    const pinnedParents = new Set(snapshot.pinnedProjectPaths.map((project) => managedWorkspaceParent(managedLayout, project)?.toLocaleLowerCase()));
    return [...managedLayout.projects].sort((left, right) => {
      const leftPinned = pinnedParents.has(left.toLocaleLowerCase());
      const rightPinned = pinnedParents.has(right.toLocaleLowerCase());
      if (leftPinned !== rightPinned) return leftPinned ? -1 : 1;
      if (snapshot.settings.workspaceSort === "name")
        return projectName(left).localeCompare(
          projectName(right),
          language === "zh" ? "zh-CN" : "en-US",
          { sensitivity: "base" },
        );
      return (
        (latestByProject.get(right) ?? 0) - (latestByProject.get(left) ?? 0) ||
        (originalIndex.get(left) ?? 0) - (originalIndex.get(right) ?? 0)
      );
    });
  }, [
    language,
    snapshot.pinnedProjectPaths,
    snapshot.projectAliases,
    snapshot.projects,
    snapshot.settings.workspaceSort,
    sessionsByProject,
    managedLayout,
  ]);
  const importantProjects = useMemo(() => {
    const importantIds = new Set<string>([
      ...(activeId ? [activeId] : []),
      ...snapshot.pinnedSessionIds,
      ...snapshot.unreadSessionIds,
    ]);
    for (const session of snapshot.daemon.sessions) {
      if (
        (session.pendingPermissions ?? 0) +
          (session.pendingQuestions ?? 0) >
          0 ||
        ["running", "starting", "waiting_approval", "waiting_input"].includes(
          session.status,
        )
      )
        importantIds.add(session.id);
    }
    const projects = new Set<string>();
    for (const id of importantIds) {
      const session = sessionsById.get(id) ?? pinned.find((item) => item.id === id);
      if (!session) continue;
      const project = projectForSession(snapshot.projects, session);
      if (project) {
        const parent = managedWorkspaceParent(managedLayout, project);
        if (parent) projects.add(parent);
      }
    }
    return projects;
  }, [
    activeId,
    pinned,
    sessionsById,
    snapshot.daemon.sessions,
    snapshot.pinnedSessionIds,
    snapshot.projects,
    snapshot.unreadSessionIds,
    managedLayout,
  ]);
  const visibleProjects = useMemo(() => {
    const important = sortedProjects.filter((project) =>
      importantProjects.has(project),
    );
    const remaining = sortedProjects.filter(
      (project) => !importantProjects.has(project),
    );
    const selected = new Set([
      ...important,
      ...remaining.slice(
        0,
        Math.max(0, projectLimit - important.length),
      ),
    ]);
    return sortedProjects.filter((project) => selected.has(project));
  }, [importantProjects, projectLimit, sortedProjects]);
  const hiddenProjectCount = Math.max(0, sortedProjects.length - visibleProjects.length);
  const loadMorePinned = useCallback(() => {
    if (!pinnedPage?.nextCursor || pinnedLoading) return;
    const generation = pinnedGeneration.current;
    setPinnedLoading(true);
    setPinnedLimit((current) => current + SIDEBAR_PINNED_PREVIEW_LIMIT);
    void window.prospero
      .listSessions({
        ids: pinnedSessionRequestIds,
        cursor: pinnedPage.nextCursor,
        limit: SIDEBAR_PINNED_PREVIEW_LIMIT,
      })
      .then((next) => {
        if (pinnedGeneration.current !== generation) return;
        setPinnedPage((current) =>
          current
            ? {
                ...next,
                items: [...current.items, ...next.items],
              }
            : next,
        );
      })
      .catch(() => undefined)
      .finally(() => {
        if (pinnedGeneration.current === generation) setPinnedLoading(false);
      });
  }, [pinnedLoading, pinnedPage?.nextCursor, pinnedSessionRequestIds]);
  const loadMoreSearch = useCallback(() => {
    if (
      !searchPage?.nextCursor ||
      searchLoading ||
      searchPageQuery !== deferredSessionQuery
    )
      return;
    setSearchLoading(true);
    setSearchError(false);
    const generation = searchGeneration.current;
    const query = deferredSessionQuery;
    const cursor = searchPage.nextCursor;
    setSearchLimit((current) =>
      Math.min(SIDEBAR_SEARCH_VISIBLE_LIMIT, current + SIDEBAR_SEARCH_PAGE_SIZE),
    );
    void window.prospero
      .listSessions({
        query,
        cursor,
        limit: SIDEBAR_SEARCH_PAGE_SIZE,
      })
      .then((next) => {
        if (searchGeneration.current !== generation) return;
        setSearchPage((current) =>
          current && searchPageQuery === query
            ? { ...next, items: [...current.items, ...next.items] }
            : current,
        );
      })
      .catch(() => {
        if (searchGeneration.current === generation) setSearchError(true);
      })
      .finally(() => {
        if (searchGeneration.current === generation) setSearchLoading(false);
      });
  }, [
    deferredSessionQuery,
    searchLoading,
    searchPage?.nextCursor,
    searchPageQuery,
  ]);
  const renderNav = (items: NavItem[]) =>
    items.map((item) => (
      <SidebarMenuItem key={item.id}>
        <SidebarMenuButton
          data-liquid-glass="nav"
          isActive={view === item.id}
          aria-current={view === item.id ? "page" : undefined}
          tooltip={navLabel(item.id, t)}
          onClick={() => selectView(item.id)}
        >
          <item.icon />
          <span>{navLabel(item.id, t)}</span>
        </SidebarMenuButton>
      </SidebarMenuItem>
    ));
  const renderProject = (project: string): ReactNode => {
    const managedWorkspace = managedLayout.byPath.get(project)?.workspace;
    const childGroups = managedLayout.groups.filter((group) => group.project === project);
    const sessions = sessionsByProject.get(project) ?? [];
    // 归档的会话从主列表收起。搜索时不过滤 —— 明确搜某个东西的人
    // 是想找到它,而不是被"你把它归档过"挡回来。
    const matchingSessions = sidebarProjectSessions(sessions, snapshot.archivedSessionIds, normalizedSessionQuery);
    const projectSessionCount = matchingSessions.length + childGroups.reduce((total, group) => total + group.workspaces.reduce(
      (count, workspace) => count + sidebarProjectSessions(sessionsByProject.get(workspace.path) ?? [], snapshot.archivedSessionIds, normalizedSessionQuery).length, 0,
    ), 0);
    if (normalizedSessionQuery && matchingSessions.length === 0)
      return null;
    const fallback =
      project.split(/[\\/]/).filter(Boolean).at(-1) ?? project;
    const name =
      snapshot.projectAliases[project.toLocaleLowerCase()] ||
      managedWorkspace?.taskTitle ||
      fallback;
    const projectPinned = snapshot.pinnedProjectPaths.some(
      (path) =>
        path.toLocaleLowerCase() ===
        project.toLocaleLowerCase(),
    );
    const projectOpen = expandedProjects.has(project);
    const sessionLimit = Math.min(
      matchingSessions.length,
      sessionLimits[project] ?? SIDEBAR_SESSION_PREVIEW_LIMIT,
    );
    const showsAllSessions = sessionLimit >= matchingSessions.length;
    const visibleSessions = matchingSessions.slice(0, sessionLimit);
    const hiddenSessionCount = matchingSessions.length - sessionLimit;
    const nextSessionCount = Math.min(
      hiddenSessionCount,
      24,
    );
    const renderSession = (session: SessionInfo): ReactNode => isProsperoBotSession(session) ? null : <WorkspaceSessionRow
      key={session.id} session={session} active={view === "workspaces" && !selectedSwarmId && activeId === session.id}
      unread={snapshot.unreadSessionIds.includes(session.id)} archived={Boolean(session.archived) || snapshot.archivedSessionIds.includes(session.id)}
      onToggleArchive={onToggleArchive} pinned={snapshot.pinnedSessionIds.includes(session.id)} onOpenSession={selectSession}
      onTogglePin={onTogglePin} onRenameSession={onRenameSession} onDuplicateSession={onDuplicateSession} onForkSession={onForkSession} onSetUnread={onSetUnread}
    />;
    const projectSwarms = activeSwarms.filter((item) => {
      const root = projectForWorkspacePath(snapshot.projects, item.workspace) ?? item.workspace;
      return root.toLocaleLowerCase() === project.toLocaleLowerCase();
    });
    return (
      <Collapsible
        key={project}
        open={expandedProjects.has(project)}
        onOpenChange={(open) =>
          setExpandedProjects((current) => {
            const next = new Set(current);
            if (open) next.add(project);
            else next.delete(project);
            return next;
          })
        }
        className="group/project"
      >
        <SidebarMenuItem className="workspace-project-item">
          <ContextMenu>
          <ContextMenuTrigger
            render={<div className="workspace-project-context" />}
          >
          <CollapsibleTrigger
            render={
              <SidebarMenuButton
                className="workspace-project-button"
                tooltip={`${name}\n${project}`}
                title={project}
              />
            }
          >
            {projectOpen ? <FolderOpen /> : <Folder />}
            <span className="truncate">{name}</span>
            {projectPinned && (
              <Pin className="workspace-project-pinned" />
            )}
            {managedWorkspace?.cleaned && (
              <span className="workspace-task-cleaned">{t("已清理", "Cleaned")}</span>
            )}
            {(normalizedSessionQuery || projectSessionCount > 0) && (
              <span className="workspace-session-count">
                {normalizedSessionQuery
                  ? `${String(matchingSessions.length)}/${String(sessions.length)}`
                  : projectSessionCount}
              </span>
            )}
          </CollapsibleTrigger>
          <button
            type="button"
            data-slot="workspace-project-new-session"
            className="workspace-project-new-session"
            aria-label={t(`在 ${name} 中新建会话`, `New session in ${name}`)}
            title={t(`在 ${name} 中新建会话`, `New session in ${name}`)}
            onClick={(event) => {
              event.preventDefault();
              event.stopPropagation();
              newSession(project);
            }}
          >
            <Plus aria-hidden="true" />
          </button>
          </ContextMenuTrigger>
          <ContextMenuContent>
            <ContextMenuGroup>
              <ContextMenuLabel>{name}</ContextMenuLabel>
              <ContextMenuItem onClick={() => newSession(project)}>
                <Plus />
                {t("新建会话", "New session")}
              </ContextMenuItem>
              <ContextMenuItem onClick={() => { onOpenNewSwarm?.(project); closeMobileSidebar(); }}>
                <Boxes />
                {t("新建 Swarm", "New Swarm")}
              </ContextMenuItem>
              <ContextMenuItem onClick={() => void window.prospero.revealPath(project)}>
                <FolderOpen />
                {isMac ? t("在访达中显示", "Reveal in Finder") : t("在资源管理器中打开", "Open in Explorer")}
              </ContextMenuItem>
              <ContextMenuItem onClick={() => void window.prospero.openWindowsTerminal(project)}>
                <SquareTerminal />
                {isMac ? t("在终端中打开", "Open in Terminal") : "Windows Terminal"}
              </ContextMenuItem>
            </ContextMenuGroup>
            <ContextMenuSeparator />
            <ContextMenuGroup>
              <ContextMenuItem onClick={() => onRenameProject(project)}>
                <Pencil />
                {t("编辑名称", "Edit name")}
              </ContextMenuItem>
              <ContextMenuItem onClick={() => void window.prospero.setProjectPinned(project, !projectPinned)}>
                {projectPinned ? <PinOff /> : <Pin />}
                {projectPinned ? t("取消置顶", "Unpin") : t("置顶工作区", "Pin workspace")}
              </ContextMenuItem>
              <ContextMenuItem variant="destructive" onClick={() => void window.prospero.forgetProject(project)}>
                <X />
                {t("从列表移除", "Remove from list")}
              </ContextMenuItem>
            </ContextMenuGroup>
          </ContextMenuContent>
          </ContextMenu>
          <CollapsibleContent>
            <SidebarMenuSub>
              {projectSwarms.map((item) => {
                const isSwarmSelected = view === "workspaces" && selectedSwarmId === item.id;
                return (
                  <SidebarMenuSubItem key={`project-swarm:${item.id}`}>
                    <SidebarMenuSubButton
                      isActive={isSwarmSelected}
                      className="workspace-project-swarm-row"
                      title={`${item.title} · Swarm (${item.workspace})`}
                      onClick={() => {
                        onSelectSwarm?.(item.id);
                        closeMobileSidebar();
                      }}
                    >
                      <Boxes className="size-3.5 shrink-0" />
                      <span className="truncate">{item.title}</span>
                      <span className="workspace-project-swarm-badge">
                        <span className="swarm-sidebar-dot" data-state={item.workingCount > 0 ? "working" : "waiting"} />
                        {item.workingCount > 0 ? item.workingCount : item.waitingCount}
                      </span>
                    </SidebarMenuSubButton>
                  </SidebarMenuSubItem>
                );
              })}
              {workspacePaging ? <Suspense fallback={null}><WorkspaceHistory workspace={project} name={name} enabled={projectOpen && workspaceOpen && snapshot.daemon.running}
                revision={snapshot.daemon.workspaceCounts?.[project] ? `${snapshot.daemon.pid}:${snapshot.daemon.workspaceCounts[project].revision}` : snapshot.daemon.metadataRevision} preview={matchingSessions} activeId={activeId} pinned={snapshot.pinnedSessionIds}
                unread={snapshot.unreadSessionIds} archived={snapshot.archivedSessionIds} query={normalizedSessionQuery} onTotal={updateWorkspaceTotal} renderRow={renderSession}
              /></Suspense> : <>
              {visibleSessions.map(renderSession)}
              {matchingSessions.length >
                SIDEBAR_SESSION_PREVIEW_LIMIT && (
                <SidebarMenuSubItem className="workspace-session-more-item">
                  <button
                    type="button"
                    data-slot="workspace-session-more"
                    className="workspace-session-more"
                    aria-expanded={showsAllSessions}
                    aria-label={
                      showsAllSessions
                        ? t(
                            `收起 ${name} 的会话`,
                            `Show fewer sessions in ${name}`,
                          )
                        : t(
                            `在 ${name} 中再显示 ${String(nextSessionCount)} 个会话，剩余 ${String(hiddenSessionCount)} 个`,
                            `Show ${String(nextSessionCount)} more sessions in ${name}; ${String(hiddenSessionCount)} remaining`,
                          )
                    }
                    onClick={() =>
                      setSessionLimits((current) => ({
                        ...current,
                        [project]: nextSidebarSessionLimit(
                          sessionLimit,
                          matchingSessions.length,
                        ),
                      }))
                    }
                  >
                    <ChevronRight aria-hidden="true" />
                    <span>
                      {showsAllSessions
                        ? t("收起会话", "Show fewer")
                        : t(
                            `再显示 ${String(nextSessionCount)} 个 · 剩余 ${String(hiddenSessionCount)}`,
                            `Show ${String(nextSessionCount)} more · ${String(hiddenSessionCount)} remaining`,
                          )}
                    </span>
                  </button>
                </SidebarMenuSubItem>
              )}
              </>}
            </SidebarMenuSub>
            {childGroups.map(renderTaskGroup)}
          </CollapsibleContent>
        </SidebarMenuItem>
      </Collapsible>
    );
  };

  const renderTaskGroup = (group: ManagedWorkspaceGroup): ReactNode => {
    const activity = managedWorkspaceActivity(group.workspaces.flatMap((workspace) => sessionsByProject.get(workspace.path) ?? []));
    const repoName = group.repo.split(/[\\/]/).filter(Boolean).at(-1) ?? group.repo;
    const label = group.project ? t("任务工作区", "Task workspaces") : t(`任务工作区 · ${repoName}`, `Task workspaces · ${repoName}`);
    const open = expandedTaskGroups.has(group.key);
    return (
      <Collapsible
        key={group.key}
        open={open}
        onOpenChange={(expanded) => setExpandedTaskGroups((current) => {
          const next = new Set(current);
          if (expanded) next.add(group.key); else next.delete(group.key);
          return next;
        })}
        className="workspace-task-group"
      >
        <SidebarMenuItem>
          <CollapsibleTrigger render={<SidebarMenuButton className="workspace-task-group-button" tooltip={group.repo} />}>
            <ChevronRight className={cn("workspace-task-chevron", open && "is-open")} />
            <span className="workspace-task-group-copy">
              <span className="truncate">{label} · {group.workspaces.length}</span>
              <span className={cn("workspace-task-summary", activity.pending > 0 && "has-pending")}>
                {t(`${activity.running} 运行 · ${activity.pending} 待处理`, `${activity.running} running · ${activity.pending} pending`)}
              </span>
            </span>
          </CollapsibleTrigger>
          <CollapsibleContent>
            <SidebarMenuSub className="workspace-task-children">
              {group.workspaces.map((workspace) => renderProject(workspace.path))}
            </SidebarMenuSub>
          </CollapsibleContent>
        </SidebarMenuItem>
      </Collapsible>
    );
  };

  return (
    <Sidebar
      collapsible="icon"
      className="prospero-sidebar"
      mobileTitle={t("侧边栏", "Sidebar")}
      mobileDescription={
        shellMode === "bots"
          ? t("Bot 团队与对话话题", "Bots and conversation threads")
          : t("主导航、工作区与会话", "Main navigation, workspaces, and sessions")
      }
    >
      {(isMac || focus) && <SidebarHeader className="sidebar-shell-header">
        {isMac && <>
        <Button
          className="sidebar-new-session"
          variant="ghost"
          size="icon-sm"
          aria-label={
            shellMode === "bots"
              ? t("新建话题", "New thread")
              : t("新建会话", "New session")
          }
          title={
            shellMode === "bots"
              ? t("新建话题", "New thread")
              : t("新建会话", "New session")
          }
          onClick={() => {
            if (shellMode === "bots") {
              onNewBotThread?.();
              closeMobileSidebar();
            } else {
              newSession();
            }
          }}
        >
          <Plus />
          <span className="sidebar-new-session-label">
            {shellMode === "bots"
              ? t("新话题", "New thread")
              : t("新建会话", "New session")}
          </span>
        </Button>
        <SidebarTrigger
          className="sidebar-header-toggle"
          aria-label={open || isMobile ? t("收起侧边栏", "Collapse sidebar") : t("展开侧边栏", "Expand sidebar")}
          title={open || isMobile ? t("收起侧边栏", "Collapse sidebar") : t("展开侧边栏", "Expand sidebar")}
        />
        </>}
        {focus && <Button className="sidebar-exit-focus" variant="ghost" size="icon-sm" aria-label={t("退出专注", "Exit focus")} title={t("退出专注", "Exit focus")} onClick={onExitFocus}><Minimize2 /></Button>}
      </SidebarHeader>}
      <SidebarContent className="sidebar-content-shell">
        {onShellModeChange && (
          <div className="shell-mode-switch" role="tablist" aria-label={t("工作模式切换", "Shell mode switch")}>
            <button
              type="button"
              role="tab"
              data-slot="bot-control"
              aria-selected={shellMode === "workspace"}
              data-active={shellMode === "workspace" ? "true" : "false"}
              className="shell-mode-switch-btn"
              title={t("开发工作区模式", "Workspace mode")}
              onClick={() => {
                onShellModeChange("workspace");
                closeMobileSidebar();
              }}
            >
              <FolderKanban />
              <span>{t("工作区", "Workspaces")}</span>
            </button>
            <button
              type="button"
              role="tab"
              data-slot="bot-control"
              aria-selected={shellMode === "bots"}
              data-active={shellMode === "bots" ? "true" : "false"}
              className="shell-mode-switch-btn"
              title={t("Bot 模式（GrokBot / Muse）", "Bot mode")}
              onClick={() => {
                onShellModeChange("bots");
                closeMobileSidebar();
              }}
            >
              <Bot />
              <span>{t("Bot", "Bots")}</span>
            </button>
          </div>
        )}
        {shellMode === "bots" ? (
          <div className="sidebar-workspace-scroll" role="region" aria-label={t("Bot 与话题", "Bots and threads")}>
            {!snapshot.daemon.running && (
              <SidebarGroup>
                <SidebarGroupContent>
                  <SidebarMenu>
                    <SidebarMenuItem>
                      <SidebarMenuButton
                        className="sidebar-attention-row tone-danger"
                        disabled={snapshot.daemon.starting}
                        onClick={() => void window.prospero.startDaemon()}
                      >
                        <WifiOff />
                        <span className="truncate">{snapshot.daemon.starting ? t("正在连接服务…", "Connecting…") : t("Daemon 离线 · 点击重连", "Daemon offline · Reconnect")}</span>
                      </SidebarMenuButton>
                    </SidebarMenuItem>
                  </SidebarMenu>
                </SidebarGroupContent>
              </SidebarGroup>
            )}
            <SidebarGroup className="workspace-sidebar-group">
              <SidebarGroupLabel>
                <span>{t("主控 Bot", "Master Bot")}</span>
              </SidebarGroupLabel>
              <SidebarGroupContent>
                <SidebarMenu>
                  {bots.filter((bot) => bot.kind === "master").map((bot) => {
                    const isSelected = view === "workspaces" && selectedBotId === bot.id;
                    return (
                      <SidebarMenuItem key={bot.id}>
                        <SidebarMenuButton
                          size="lg"
                          className="bot-roster-button"
                          isActive={isSelected}
                          tooltip={`${bot.name} · ${bot.agent}${bot.model ? ` / ${bot.model}` : ""}`}
                          onClick={() => {
                            onSelectBot?.(bot.id);
                            closeMobileSidebar();
                          }}
                        >
                          <span className="bot-roster-row">
                            <span className="bot-roster-avatar" aria-hidden="true">{bot.avatar}</span>
                            <span className="bot-roster-copy">
                              <span className="bot-roster-name-line">
                                <span className="truncate font-medium">{bot.name}</span>
                                {bot.unreadProactiveCount > 0 && (
                                  <span className="bot-unread-pill">{bot.unreadProactiveCount}</span>
                                )}
                                {bot.feishu.enabled && <span className="bot-feishu-dot" data-state={bot.feishuStatus.state} />}
                                {bot.threads.length > 0 && (
                                  <span className="bot-roster-count">{bot.threads.length}</span>
                                )}
                              </span>
                              <span className="bot-roster-meta truncate">
                                <AgentLogo agent={bot.agent} size={11} decorative />
                                <span className="truncate">{bot.agent}{bot.model ? ` · ${bot.model}` : ""}</span>
                              </span>
                            </span>
                          </span>
                        </SidebarMenuButton>
                        <DropdownMenu>
                          <DropdownMenuTrigger
                            render={
                              <SidebarMenuAction
                                showOnHover
                                aria-label={t("Bot 操作", "Bot actions")}
                                title={t("更多操作", "More")}
                              >
                                <MoreHorizontal />
                              </SidebarMenuAction>
                            }
                          />
                          <DropdownMenuContent align="end" side="right">
                            <DropdownMenuItem onClick={() => { onNewBotThread?.(bot.id); closeMobileSidebar(); }}>
                              <Plus />{t("新建话题", "New thread")}
                            </DropdownMenuItem>
                            <DropdownMenuItem onClick={() => { onEditBot?.(bot); closeMobileSidebar(); }}>
                              <Settings />{t("配置 Bot", "Configure Bot")}
                            </DropdownMenuItem>
                          </DropdownMenuContent>
                        </DropdownMenu>
                      </SidebarMenuItem>
                    );
                  })}
                </SidebarMenu>
              </SidebarGroupContent>
            </SidebarGroup>
            <SidebarSeparator className="sidebar-detail-section" />
            <SidebarGroup className="workspace-sidebar-group">
              <SidebarGroupLabel>
                <span>{t("子 Bot 团队", "Sub-Bots")}</span>
              </SidebarGroupLabel>
              <SidebarGroupAction
                aria-label={t("新建子 Bot", "New Sub-Bot")}
                title={t("新建子 Bot", "New Sub-Bot")}
                onClick={() => {
                  onOpenNewBot?.();
                  closeMobileSidebar();
                }}
              >
                <Plus />
              </SidebarGroupAction>
              <SidebarGroupContent>
                <SidebarMenu>
                  {bots.filter((bot) => bot.kind === "sub").map((bot) => {
                    const isSelected = view === "workspaces" && selectedBotId === bot.id;
                    return (
                      <SidebarMenuItem key={bot.id}>
                        <SidebarMenuButton
                          size="lg"
                          className="bot-roster-button"
                          isActive={isSelected}
                          tooltip={`${bot.name} · ${bot.agent}${bot.model ? ` / ${bot.model}` : ""}`}
                          onClick={() => {
                            onSelectBot?.(bot.id);
                            closeMobileSidebar();
                          }}
                        >
                          <span className="bot-roster-row">
                            <span className="bot-roster-avatar" aria-hidden="true">{bot.avatar}</span>
                            <span className="bot-roster-copy">
                              <span className="bot-roster-name-line">
                                <span className="truncate font-medium">{bot.name}</span>
                                {bot.unreadProactiveCount > 0 && (
                                  <span className="bot-unread-pill">{bot.unreadProactiveCount}</span>
                                )}
                                {bot.feishu.enabled && <span className="bot-feishu-dot" data-state={bot.feishuStatus.state} />}
                                {bot.threads.length > 0 && (
                                  <span className="bot-roster-count">{bot.threads.length}</span>
                                )}
                              </span>
                              <span className="bot-roster-meta truncate">
                                <AgentLogo agent={bot.agent} size={11} decorative />
                                <span className="truncate">{bot.agent}{bot.model ? ` · ${bot.model}` : ""}</span>
                              </span>
                            </span>
                          </span>
                        </SidebarMenuButton>
                        <DropdownMenu>
                          <DropdownMenuTrigger
                            render={
                              <SidebarMenuAction
                                showOnHover
                                aria-label={t("Bot 操作", "Bot actions")}
                                title={t("更多操作", "More")}
                              >
                                <MoreHorizontal />
                              </SidebarMenuAction>
                            }
                          />
                          <DropdownMenuContent align="end" side="right">
                            <DropdownMenuItem onClick={() => { onNewBotThread?.(bot.id); closeMobileSidebar(); }}>
                              <Plus />{t("新建话题", "New thread")}
                            </DropdownMenuItem>
                            <DropdownMenuItem onClick={() => { onEditBot?.(bot); closeMobileSidebar(); }}>
                              <Settings />{t("配置模型与飞书 IM", "Configure model & Feishu")}
                            </DropdownMenuItem>
                          </DropdownMenuContent>
                        </DropdownMenu>
                      </SidebarMenuItem>
                    );
                  })}
                  {bots.filter((bot) => bot.kind === "sub").length === 0 && (
                    <SidebarMenuItem>
                      <SidebarMenuButton onClick={() => { onOpenNewBot?.(); closeMobileSidebar(); }}>
                        <Plus />
                        <span>{t("创建第一个子 Bot", "Create first Sub-Bot")}</span>
                      </SidebarMenuButton>
                    </SidebarMenuItem>
                  )}
                </SidebarMenu>
              </SidebarGroupContent>
            </SidebarGroup>
          </div>
        ) : (
        <>
        <div className="sidebar-workspace-scroll" role="region" aria-label={t("工作区与会话", "Workspaces and sessions")}>
        {((attention.approvalSessions.length + attention.questionSessions.length) > 0 || !snapshot.daemon.running) && <>
          <SidebarSeparator className="sidebar-detail-section" />
          <Collapsible
            open={attentionOpen}
            onOpenChange={setAttentionOpen}
            className="group/attention sidebar-detail-section sidebar-attention-group"
          >
            <SidebarGroup className="workspace-sidebar-group">
              <SidebarGroupLabel render={<CollapsibleTrigger />}>
                <span>{t("待处理", "Needs attention")}</span>
                <span className="sidebar-attention-count">{attention.approvalSessions.length + attention.questionSessions.length + (!snapshot.daemon.running ? 1 : 0)}</span>
                <ChevronRight className="workspace-group-chevron" />
              </SidebarGroupLabel>
              <CollapsibleContent>
                <SidebarGroupContent>
                  <SidebarMenu className="sidebar-attention-list">
                    {!snapshot.daemon.running && (
                      <SidebarMenuItem>
                        <SidebarMenuButton
                          className="sidebar-attention-row tone-danger"
                          disabled={snapshot.daemon.starting}
                          tooltip={snapshot.daemon.lastError || t("本地服务离线，点击连接", "Local runtime offline; click to connect")}
                          onClick={() => void window.prospero.startDaemon()}
                        >
                          <WifiOff />
                          <span className="truncate">{snapshot.daemon.starting ? t("正在连接服务…", "Connecting…") : t("Daemon 离线 · 点击重连", "Daemon offline · Reconnect")}</span>
                        </SidebarMenuButton>
                      </SidebarMenuItem>
                    )}
                    {attention.approvalSessions.slice(0, 4).map((session) => (
                      <SidebarMenuItem key={`attn-approval:${session.id}`}>
                        <SidebarMenuButton
                          className="sidebar-attention-row"
                          isActive={view === "workspaces" && activeId === session.id}
                          tooltip={`${sidebarSessionLabel(session)} · ${t("等待确认", "Needs approval")}`}
                          onClick={() => selectSession(session.id, session)}
                        >
                          <ListChecks className="tone-warning" />
                          <span className="truncate">{sidebarSessionLabel(session)}</span>
                          <span className="sidebar-attention-badge">{pendingRequests(session, "approvals")}</span>
                        </SidebarMenuButton>
                      </SidebarMenuItem>
                    ))}
                    {attention.questionSessions.slice(0, 4).map((session) => (
                      <SidebarMenuItem key={`attn-question:${session.id}`}>
                        <SidebarMenuButton
                          className="sidebar-attention-row"
                          isActive={view === "workspaces" && activeId === session.id}
                          tooltip={`${sidebarSessionLabel(session)} · ${t("等待回答", "Needs reply")}`}
                          onClick={() => selectSession(session.id, session)}
                        >
                          <MessageSquare className="tone-warning" />
                          <span className="truncate">{sidebarSessionLabel(session)}</span>
                          <span className="sidebar-attention-badge">{pendingRequests(session, "questions")}</span>
                        </SidebarMenuButton>
                      </SidebarMenuItem>
                    ))}
                  </SidebarMenu>
                </SidebarGroupContent>
              </CollapsibleContent>
            </SidebarGroup>
          </Collapsible>
        </>}
        {(pinned.length > 0 || pinnedLoading) && <>
          <SidebarSeparator className="sidebar-detail-section" />
          <SidebarGroup className="sidebar-detail-section">
            <SidebarGroupLabel>
              {t("置顶", "Pinned")}
              {snapshot.daemon.sessionSummary?.truncated && pinned.length > 0 && (
                <span className="workspace-session-count">
                  {pinned.length}
                </span>
              )}
            </SidebarGroupLabel>
            <SidebarGroupContent>
              <SidebarMenu>
                {pinned.slice(0, pinnedLimit).map((session) => (
                  <PinnedSessionRow
                    key={session.id}
                    session={session}
                    active={view === "workspaces" && activeId === session.id}
                    unread={snapshot.unreadSessionIds.includes(session.id)}
                    onOpenSession={selectSession}
                    onTogglePin={onTogglePin}
                    onToggleArchive={onToggleArchive}
                    onRenameSession={onRenameSession}
                    onDuplicateSession={onDuplicateSession}
                    onForkSession={onForkSession}
                    onSetUnread={onSetUnread}
                  />
                ))}
                {pinned.length === 0 && pinnedLoading && (
                  <SidebarMenuItem className="workspace-search-summary" aria-live="polite">
                    <Spinner />
                    <span>{t("正在载入置顶会话…", "Loading pinned sessions…")}</span>
                  </SidebarMenuItem>
                )}
                {(pinned.length > pinnedLimit || pinnedPage?.nextCursor) && (
                  <SidebarMenuItem className="workspace-session-more-item">
                    <button
                      type="button"
                      data-slot="workspace-session-more"
                      className="workspace-session-more"
                      aria-label={t(
                        `显示更多置顶会话`,
                        "Show more pinned sessions",
                      )}
                      onClick={() => {
                        if (pinned.length > pinnedLimit)
                          setPinnedLimit((current) =>
                            current + SIDEBAR_PINNED_PREVIEW_LIMIT,
                          );
                        else loadMorePinned();
                      }}
                    >
                      {pinnedLoading ? <Spinner /> : <ChevronRight aria-hidden="true" />}
                      <span>
                        {t("显示更多置顶会话", "Show more pinned sessions")}
                      </span>
                    </button>
                  </SidebarMenuItem>
                )}
              </SidebarMenu>
            </SidebarGroupContent>
          </SidebarGroup>
        </>}
        {hasSidebarSwarmSection && (
          <>
            <SidebarSeparator className="sidebar-detail-section" />
            <Collapsible
              open={unmappedActiveSwarms.length > 0 ? swarmsOpen : swarmArchiveOpen}
              onOpenChange={unmappedActiveSwarms.length > 0 ? setSwarmsOpen : setSwarmArchiveOpen}
              className="group/swarms sidebar-detail-section"
            >
              <SidebarGroup className="workspace-sidebar-group" data-testid="sidebar-swarms-group">
                <SidebarGroupLabel render={<CollapsibleTrigger />}>
                  <span>
                    {unmappedActiveSwarms.length > 0
                      ? t("Swarm 协同", "Swarms")
                      : t("Swarm 归档", "Archived Swarms")}
                  </span>
                  <span className="ml-1.5 workspace-session-count">
                    {unmappedActiveSwarms.length > 0 ? unmappedActiveSwarms.length : archivedSwarms.length}
                  </span>
                  <ChevronRight className="workspace-group-chevron" />
                </SidebarGroupLabel>
                <CollapsibleContent>
                  <SidebarGroupContent>
                    <SidebarMenu>
                      {(unmappedActiveSwarms.length > 0 ? unmappedActiveSwarms : archivedSwarms).map((item) =>
                        renderSwarmSidebarItem(item, unmappedActiveSwarms.length === 0),
                      )}
                    </SidebarMenu>
                    {unmappedActiveSwarms.length > 0 && archivedSwarms.length > 0 && (
                      <Collapsible
                        open={swarmArchiveOpen}
                        onOpenChange={setSwarmArchiveOpen}
                        className="group/swarm-archive mt-1"
                      >
                        <SidebarGroup className="workspace-sidebar-group p-0">
                          <SidebarGroupLabel render={<CollapsibleTrigger />}>
                            <span>{t("归档", "Archived")}</span>
                            <span className="ml-1.5 workspace-session-count">
                              {archivedSwarms.length}
                            </span>
                            <ChevronRight className="workspace-group-chevron" />
                          </SidebarGroupLabel>
                          <CollapsibleContent>
                            <SidebarGroupContent>
                              <SidebarMenu>
                                {archivedSwarms.map((item) => renderSwarmSidebarItem(item, true))}
                              </SidebarMenu>
                            </SidebarGroupContent>
                          </CollapsibleContent>
                        </SidebarGroup>
                      </Collapsible>
                    )}
                  </SidebarGroupContent>
                </CollapsibleContent>
              </SidebarGroup>
            </Collapsible>
          </>
        )}
        <SidebarSeparator className="sidebar-detail-section" />
        <Collapsible
          open={workspaceOpen}
          onOpenChange={setWorkspaceOpen}
          className="group/workspaces sidebar-detail-section"
        >
          <SidebarGroup className="workspace-sidebar-group">
            <SidebarGroupLabel render={<CollapsibleTrigger />}>
              <span>{t("工作区", "Workspaces")}</span>
              <ChevronRight className="workspace-group-chevron" />
            </SidebarGroupLabel>
            <SidebarGroupAction
              className="right-10"
              aria-label={t("新增工作区", "Add workspace")}
              title={t("新增工作区", "Add workspace")}
              onClick={chooseProject}
            >
              <Plus />
            </SidebarGroupAction>
            <DropdownMenu>
              <DropdownMenuTrigger
                render={
                  <SidebarGroupAction
                    data-testid="workspace-more"
                    aria-label={t("工作区更多操作", "More workspace actions")}
                    title={t("更多", "More")}
                  >
                    <MoreHorizontal />
                  </SidebarGroupAction>
                }
              />
              <DropdownMenuContent align="end" side="right">
                <DropdownMenuGroup>
                  <DropdownMenuLabel>
                    {t("工作区", "Workspaces")}
                  </DropdownMenuLabel>
                  <DropdownMenuItem onClick={() => setArchiveOpen(true)}><Archive />{t("已归档聊天", "Archived chats")}</DropdownMenuItem>
                  <DropdownMenuItem
                    onClick={chooseProject}
                  >
                    <FolderPlus />
                    {t("添加工作区", "Add workspace")}
                  </DropdownMenuItem>
                  <DropdownMenuItem
                    onClick={() => {
                      setExpandedProjects(new Set(snapshot.projects));
                      setExpandedTaskGroups(new Set(managedLayout.groups.map((group) => group.key)));
                    }}
                  >
                    <FolderOpen />
                    {t("全部展开", "Expand all")}
                  </DropdownMenuItem>
                  <DropdownMenuItem
                    onClick={() => {
                      setExpandedProjects(new Set());
                      setExpandedTaskGroups(new Set());
                    }}
                  >
                    <Folder />
                    {t("全部折叠", "Collapse all")}
                  </DropdownMenuItem>
                </DropdownMenuGroup>
                <DropdownMenuSeparator />
                <DropdownMenuGroup>
                  <DropdownMenuLabel>
                    {t("排序方式", "Sort by")}
                  </DropdownMenuLabel>
                  <DropdownMenuRadioGroup
                    value={snapshot.settings.workspaceSort}
                    onValueChange={(value) => {
                      if (value === "recent" || value === "name")
                        void window.prospero.updateSettings({
                          workspaceSort: value,
                        });
                    }}
                  >
                    <DropdownMenuRadioItem value="recent">
                      <Clock3 />
                      {t("最近使用", "Recent")}
                    </DropdownMenuRadioItem>
                    <DropdownMenuRadioItem value="name">
                      <ArrowDownAZ />
                      {t("名称", "Name")}
                    </DropdownMenuRadioItem>
                  </DropdownMenuRadioGroup>
                </DropdownMenuGroup>
              </DropdownMenuContent>
            </DropdownMenu>
            <div className="workspace-session-search">
              <Search aria-hidden="true" />
              <Input
                type="search"
                maxLength={SEARCH_QUERY_MAX_LENGTH}
                value={sessionQuery}
                onChange={(event) => setSessionQuery(event.target.value)}
                placeholder={t("搜索会话、状态或路径", "Search sessions, status, or path")}
                aria-label={t("搜索会话", "Search sessions")}
              />
            </div>
            <CollapsibleContent>
              <SidebarGroupContent>
                <SidebarMenu>
                  {normalizedSessionQuery ? (
                    <>
                      <SidebarMenuItem className="workspace-search-summary" aria-live="polite">
                        <span>
                          {searchLoading
                            ? t("正在搜索会话…", "Searching sessions…")
                            : searchError ? t("搜索未完成，以下仅为已加载的会话", "Search incomplete; showing loaded sessions only") : t(
                                `找到 ${String(searchResultTotal)} 个会话`,
                                `Found ${String(searchResultTotal)} sessions`,
                              )}
                        </span>
                      </SidebarMenuItem>
                      {searchError && <SidebarMenuItem>
                        <Button variant="ghost" size="sm" onClick={() => setSearchRetry(value => value + 1)}>
                          <RefreshCw />{t("重试搜索", "Retry search")}
                        </Button>
                      </SidebarMenuItem>}
                      <SidebarMenuSub>
                        {visibleSearchSessions.map((session) => {
                          const project = projectForSession(snapshot.projects, session);
                          const managed = project ? managedLayout.byPath.get(project) : undefined;
                          const parent = managed?.group.project ?? managed?.group.repo;
                          const parentName = parent ? snapshot.projectAliases[parent.toLocaleLowerCase()] || parent.split(/[\\/]/).filter(Boolean).at(-1) || parent : undefined;
                          return <Fragment key={session.id}>
                          {managed && (
                            <SidebarMenuSubItem className="workspace-task-search-parent" title={`${parent}\n${project}`}>
                              <span className="truncate">{parentName} / {managed.workspace.taskTitle ?? t("任务工作区", "Task workspace")}</span>
                            </SidebarMenuSubItem>
                          )}
                          <WorkspaceSessionRow
                            session={session}
                            active={view === "workspaces" && activeId === session.id}
                            unread={snapshot.unreadSessionIds.includes(session.id)}
                            archived={snapshot.archivedSessionIds.includes(session.id)}
                            onToggleArchive={onToggleArchive}
                            pinned={snapshot.pinnedSessionIds.includes(session.id)}
                            onOpenSession={selectSession}
                            onTogglePin={onTogglePin}
                            onRenameSession={onRenameSession}
                            onDuplicateSession={onDuplicateSession} onForkSession={onForkSession}
                            onSetUnread={onSetUnread}
                          />
                          </Fragment>;
                        })}
                        {searchSessions.length === 0 && !searchLoading && !searchError && (
                          <SidebarMenuSubItem className="workspace-search-empty">
                            {t("没有匹配的会话", "No matching sessions")}
                          </SidebarMenuSubItem>
                        )}
                        {(searchSessions.length > visibleSearchSessions.length ||
                          (searchPage?.nextCursor &&
                            searchPageQuery === deferredSessionQuery &&
                            searchLimit < SIDEBAR_SEARCH_VISIBLE_LIMIT)) && (
                            <SidebarMenuSubItem className="workspace-session-more-item">
                              <button
                                type="button"
                                data-slot="workspace-session-more"
                                className="workspace-session-more"
                                aria-label={t("显示更多搜索结果", "Show more search results")}
                                onClick={() => {
                                  if (
                                    searchSessions.length >
                                    visibleSearchSessions.length
                                  )
                                    setSearchLimit((current) =>
                                      Math.min(
                                        SIDEBAR_SEARCH_VISIBLE_LIMIT,
                                        current + SIDEBAR_SEARCH_PAGE_SIZE,
                                      ),
                                    );
                                  else loadMoreSearch();
                                }}
                              >
                                {searchLoading ? <Spinner /> : <ChevronRight aria-hidden="true" />}
                                <span>{t("显示更多搜索结果", "Show more search results")}</span>
                              </button>
                            </SidebarMenuSubItem>
                          )}
                      </SidebarMenuSub>
                    </>
                  ) : (
                  <>
                    {visibleProjects.map(renderProject)}
                    {managedLayout.groups.filter((group) => !group.project).map(renderTaskGroup)}
                  </>
                  )}
                  {!normalizedSessionQuery && hiddenProjectCount > 0 && (
                    <SidebarMenuItem className="workspace-session-more-item">
                      <button
                        type="button"
                        data-slot="workspace-session-more"
                        className="workspace-session-more"
                        aria-label={t(
                          `显示更多工作区，剩余 ${String(hiddenProjectCount)}`,
                          `Show more workspaces; ${String(hiddenProjectCount)} remaining`,
                        )}
                        onClick={() =>
                          setProjectLimit((current) =>
                            current + SIDEBAR_PROJECT_PAGE_SIZE,
                          )
                        }
                      >
                        <ChevronRight aria-hidden="true" />
                        <span>
                          {t(
                            `显示更多工作区 · 剩余 ${String(hiddenProjectCount)}`,
                            `Show more workspaces · ${String(hiddenProjectCount)} remaining`,
                          )}
                        </span>
                      </button>
                    </SidebarMenuItem>
                  )}
                  <RemoteWorkspaceList workspaces={remoteWorkspaces} activeId={activeRemoteId} query={normalizedSessionQuery} sort={snapshot.settings.workspaceSort} onOpen={(workspace, newShell) => { onOpenRemote(workspace, newShell); closeMobileSidebar(); }} onUpdate={onUpdateRemote} onForget={onForgetRemote} />
                  {remoteError && <SidebarMenuItem className="remote-workspace-load-error"><p role="alert">{remoteError}</p><Button size="sm" variant="ghost" disabled={remoteLoading} onClick={onRetryRemote}>{remoteLoading ? <Spinner /> : <RefreshCw />}{t("重试远程工作区", "Retry remote workspaces")}</Button></SidebarMenuItem>}
                  {snapshot.projects.length === 0 && remoteWorkspaces.length === 0 && (
                    <SidebarMenuItem>
                      <SidebarMenuButton
                        onClick={chooseProject}
                      >
                        <FolderPlus />
                        <span>{t("添加工作区", "Add workspace")}</span>
                      </SidebarMenuButton>
                    </SidebarMenuItem>
                  )}
                </SidebarMenu>
              </SidebarGroupContent>
            </CollapsibleContent>
          </SidebarGroup>
        </Collapsible>
        </div>
        </>
        )}
      </SidebarContent>
      <SidebarFooter className="sidebar-shell-footer">
        <nav className="sidebar-resource-nav" aria-label={t("连接与工具", "Connections & tools")}>
          <SidebarGroup>
            <SidebarGroupContent>
              <SidebarMenu className="sidebar-resource-dock">{renderNav(resourceNav)}</SidebarMenu>
            </SidebarGroupContent>
          </SidebarGroup>
        </nav>
        <SidebarMenu className="sidebar-footer-actions">
          <SidebarMenuItem>
            <HoverCard onOpenChange={handleDaemonCardOpen}>
              <HoverCardTrigger
                delay={180}
                closeDelay={160}
                render={
                  <SidebarMenuButton
                    data-testid="sidebar-daemon"
                    aria-label={t("Daemon 状态", "Daemon status")}
                    onClick={() =>
                      snapshot.daemon.running
                        ? selectView("settings")
                        : void window.prospero.startDaemon()
                    }
                  />
                }
              >
                <span className="sidebar-daemon-indicator" aria-hidden="true">
                  {snapshot.daemon.starting ? (
                    <LoaderCircle className="daemon-spinner" />
                  ) : (
                    <span className={cn("sidebar-daemon-dot", snapshot.daemon.running ? "online" : "offline")} />
                  )}
                </span>
                <span>{snapshot.daemon.starting ? t("启动中", "Starting") : "Daemon"}</span>
              </HoverCardTrigger>
              <HoverCardContent side="right" align="end" sideOffset={10} className="w-80 p-0">
                <DaemonAgentsCard snapshot={snapshot} usage={daemonUsage} loading={daemonUsageLoading} />
              </HoverCardContent>
            </HoverCard>
          </SidebarMenuItem>
          <SidebarMenuItem>
            <SidebarMenuButton
              isActive={view === "settings"}
              aria-current={view === "settings" ? "page" : undefined}
              tooltip={t("设置", "Settings")}
              onClick={() => selectView("settings")}
            >
              <Settings />
              <span>{t("设置", "Settings")}</span>
            </SidebarMenuButton>
          </SidebarMenuItem>
        </SidebarMenu>
      </SidebarFooter>
      {archiveOpen && <Suspense fallback={null}><ArchivedChatsDialog ids={snapshot.archivedSessionIds} onClose={() => setArchiveOpen(false)} onOpen={selectSession} /></Suspense>}
      <SidebarRail
        aria-label={t("调整侧栏宽度", "Resize sidebar")}
        title={t("拖动调整宽度 · 双击恢复默认", "Drag to resize · Double-click to reset")}
      />
    </Sidebar>
  );
});

function ProjectRenameDialog({
  project,
  currentName,
  open,
  onOpenChange,
}: {
  project: string | undefined;
  currentName: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useLocale();
  const [name, setName] = useState(currentName);
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(false);
  const [error, setError] = useState<string>();
  useEffect(() => {
    if (open) {
      setName(currentName);
      setError(undefined);
    }
  }, [open, currentName]);
  const save = async (): Promise<void> => {
    if (busyRef.current || !project || !name.trim()) return;
    busyRef.current = true;
    setBusy(true);
    setError(undefined);
    try {
      await window.prospero.renameProject(project, name);
      onOpenChange(false);
    } catch (reason) {
      setError(reportError(reason));
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  };
  return (
    <Dialog open={open} onOpenChange={(next) => { if (next || !busy) onOpenChange(next); }}>
      <DialogContent className="rename-dialog sm:max-w-md" showCloseButton={!busy} closeLabel={t("关闭", "Close")} aria-busy={busy}>
        <DialogHeader>
          <DialogTitle>
            {t("编辑工作区名称", "Edit workspace name")}
          </DialogTitle>
          <DialogDescription>
            {t(
              "只修改 Prospero 中显示的名称，不会重命名磁盘目录。",
              "This changes only the name shown in Prospero, not the folder on disk.",
            )}
          </DialogDescription>
        </DialogHeader>
        {error && (
          <Alert variant="destructive">
            <CircleAlert />
            <AlertTitle>{t("无法保存", "Unable to save")}</AlertTitle>
            <AlertDescription id="workspace-rename-error">{error}</AlertDescription>
          </Alert>
        )}
        <Field>
          <FieldLabel htmlFor="workspace-name">
            {t("显示名称", "Display name")}
          </FieldLabel>
          <Input
            id="workspace-name"
            autoFocus
            maxLength={80}
            aria-invalid={Boolean(error)}
            aria-describedby={error ? "workspace-rename-error workspace-path-description" : "workspace-path-description"}
            value={name}
            onChange={(event) => setName(event.target.value)}
            onKeyDown={(event) => {
              if (!event.nativeEvent.isComposing && event.key === "Enter" && !busy) void save();
            }}
          />
          <FieldDescription id="workspace-path-description" className="truncate" title={project}>
            {project}
          </FieldDescription>
        </Field>
        <DialogFooter>
          <Button variant="outline" disabled={busy} onClick={() => onOpenChange(false)}>
            {t("取消", "Cancel")}
          </Button>
          <Button disabled={busy || !name.trim()} onClick={() => void save()}>
            {busy && <Spinner data-icon="inline-start" />}
            {t("保存", "Save")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function SessionRenameDialog({
  session,
  open,
  onOpenChange,
}: {
  session: SessionInfo | undefined;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useLocale();
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(false);
  const [error, setError] = useState<string>();
  useEffect(() => {
    if (open) {
      setName(session ? sessionLabel(session) : "");
      setError(undefined);
    }
  }, [open, session]);
  const save = async (): Promise<void> => {
    if (busyRef.current || !session || !name.trim()) return;
    busyRef.current = true;
    setBusy(true);
    setError(undefined);
    try {
      await window.prospero.renameSession(session.id, name);
      onOpenChange(false);
    } catch (reason) {
      setError(reportError(reason));
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  };
  return (
    <Dialog open={open} onOpenChange={(next) => { if (next || !busy) onOpenChange(next); }}>
      <DialogContent className="rename-dialog sm:max-w-md" showCloseButton={!busy} closeLabel={t("关闭", "Close")} aria-busy={busy}>
        <DialogHeader>
          <DialogTitle>{t("编辑会话名称", "Rename session")}</DialogTitle>
          <DialogDescription>
            {t(
              "名称只影响 Prospero 中的显示，不会改变会话内容。",
              "This changes only the name shown in Prospero, not the session content.",
            )}
          </DialogDescription>
        </DialogHeader>
        {error && (
          <Alert variant="destructive">
            <CircleAlert />
            <AlertTitle>{t("无法保存", "Unable to save")}</AlertTitle>
            <AlertDescription id="session-rename-error">{error}</AlertDescription>
          </Alert>
        )}
        <Field>
          <FieldLabel htmlFor="session-name">
            {t("显示名称", "Display name")}
          </FieldLabel>
          <Input
            id="session-name"
            autoFocus
            maxLength={120}
            aria-invalid={Boolean(error)}
            aria-describedby={error ? "session-rename-error session-path-description" : "session-path-description"}
            value={name}
            onChange={(event) => setName(event.target.value)}
            onKeyDown={(event) => {
              if (!event.nativeEvent.isComposing && event.key === "Enter" && !busy) void save();
            }}
          />
          <FieldDescription id="session-path-description" className="truncate" title={session?.cwd}>
            {session?.cwd}
          </FieldDescription>
        </Field>
        <DialogFooter>
          <Button variant="outline" disabled={busy} onClick={() => onOpenChange(false)}>
            {t("取消", "Cancel")}
          </Button>
          <Button disabled={busy || !name.trim()} onClick={() => void save()}>
            {busy && <Spinner data-icon="inline-start" />}
            {t("保存", "Save")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

type SessionCreateDraft = {
  input: SessionCreateInput;
  useSource: boolean;
  sourceSelection: SourceSelection | undefined;
};

function NewSessionDialog({
  snapshot,
  project,
  open,
  onOpenChange,
  onCreated,
  remoteWorkspaces,
  onRemoteWorkspace,
  onManageHosts,
  initialSource,
  initialTab,
  initialDraft,
  onConfigureAccounts,
  onSwitchToSwarm,
  botMode = false,
}: {
  initialDraft: SessionCreateDraft | undefined;
  onConfigureAccounts: (draft: SessionCreateDraft) => void;
  onSwitchToSwarm?: (workspace?: string) => void;
  initialTab: "session" | "workspace";
  snapshot: DesktopSnapshot;
  project: string | undefined;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onCreated: (session: SessionInfo) => void;
  remoteWorkspaces: RemoteWorkspace[];
  onRemoteWorkspace: (workspace: RemoteWorkspace, newSession?: boolean) => void;
  onManageHosts: () => void;
  initialSource: SourceSelection | undefined;
  botMode?: boolean | undefined;
}) {
  const { t, status } = useLocale();
  const [tab, setTab] = useState(initialTab);
  const independentAccounts = useMemo(() => snapshot.accounts.filter(account => !account.modelSource && !account["apiProfile"] && !account["apiProfileError"]), [snapshot.accounts]);
  const sourceSupported = snapshot.daemon.running && snapshot.daemon.capabilities?.includes("model.sources.v1") === true && typeof window.prospero.modelSourceAction === "function";
  const rememberedSource = useMemo(() => rememberedSourceSelection(), []);
  const initialAgent = initialDraft?.input.agent ?? initialSource?.agent ?? rememberedSource?.agent ?? rememberedLaunchAgent();
  const supportsInitialModelSource = initialAgent === "codex" || initialAgent === "claude" || initialAgent === "opencode" || initialAgent === "pi" || initialAgent === "agy";
  const [useSource, setUseSource] = useState(() => supportsInitialModelSource && (initialDraft?.useSource ?? (sourceSupported && Boolean(initialSource || rememberedSource))));
  const [sourceSelection, setSourceSelection] = useState<SourceSelection | undefined>(initialDraft?.sourceSelection ?? initialSource ?? (rememberedSource ? { ...rememberedSource, revision: 0 } : undefined));
  const sourceState = useModelSources(sourceSupported && useSource);
  const [input, setInput] = useState<SessionCreateInput>(initialDraft?.input ?? {
    cwd: project || snapshot.projects[0] || "",
    agent: initialAgent,
    kind: botMode || initialSource ? "structured" : rememberedLaunchKind(initialAgent),
    approvalPolicy: botMode ? "yolo" : "standard",
    accountId: initialAgent === "opencode" && !botMode && rememberedLaunchKind(initialAgent) === "pty" ? undefined : defaultSessionLaunchAccountId(independentAccounts, initialAgent),
  });
  const [terminalApprovalPolicy, setTerminalApprovalPolicy] = useState<SessionCreateInput["approvalPolicy"]>(
    initialDraft?.input.kind === "pty" && (initialDraft.input.agent === "codex" || initialDraft.input.agent === "claude" || initialDraft.input.agent === "agy")
      ? initialDraft.input.approvalPolicy
      : "yolo",
  );
  const sourceRuntimeAgent: SourceRuntimeAgent = input.agent === "claude" || input.agent === "opencode" || input.agent === "pi" || input.agent === "agy" ? input.agent : "codex";
  const sourceChoice = selectedSourceRoute(sourceState.sources, sourceSelection, sourceRuntimeAgent);
  const setSourceRuntimeAgent = (agent: SourceRuntimeAgent): void => {
    setInput((current) => ({
      ...current,
      agent,
      accountId: defaultSessionLaunchAccountId(independentAccounts, agent),
      model: undefined,
      effort: undefined,
      kind: rememberedLaunchKind(agent),
    }));
  };
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(false);
  const [choosingWorkspace, setChoosingWorkspace] = useState(false);
  const [remoteId, setRemoteId] = useState<string>();
  const remoteTarget = remoteWorkspaces.find(workspace => workspace.id === remoteId);
  const [error, setError] = useState<string>();
  const workspaceSelectRef = useRef<HTMLSelectElement>(null);
  const launchWorkspaces = useMemo(
    () => sessionLaunchWorkspaces(snapshot),
    [snapshot],
  );
  const launchAccounts = useMemo(
    () => sessionLaunchAccounts(independentAccounts, input.agent),
    [input.agent, independentAccounts],
  );
  const selectedAccount = launchAccounts.find(
    (account) => account.id === input.accountId,
  );
  const requiresStructured = sessionLaunchRequiresStructured(selectedAccount);
  const selectedKind: SessionCreateInput["kind"] = botMode ? "structured" : useSource ? (sourceChoice?.route.protocol === "openai_chat_completions" && sourceRuntimeAgent !== "pi" && sourceRuntimeAgent !== "agy" ? "structured" : input.kind) : requiresStructured ? "structured" : input.kind;
  const managedAgentTerminal = selectedKind === "pty" && (input.agent === "codex" || input.agent === "claude" || input.agent === "agy");
  const selectedApprovalPolicy = managedAgentTerminal ? terminalApprovalPolicy : input.approvalPolicy;
  const supportsApprovalPolicy = selectedKind === "structured" || input.agent === "codex" || input.agent === "claude" || input.agent === "agy";
  const accountCanLaunch = useSource ? sourceSupported && Boolean(sourceChoice) : !selectedAccount?.apiProfileError && (selectedAccount?.capabilities?.sessionKinds.includes(selectedKind) ?? (input.agent !== "opencode" || selectedKind === "pty"));
  const selectedWorkspace = launchWorkspaces.find(
    (workspace) => workspace.path === input.cwd,
  );
  // 对话框打开时刷新一次账号。主进程在 daemon 就绪时已经灌过一份,但 daemon
  // 可能是后启动的,账号也可能在别处刚被创建/删除 —— 这里兜住那些情况。
  useEffect(() => {
    if (!open || tab !== "session") return;
    void window.prospero
      .accountAction({ type: "agent.accounts.list", requestId: crypto.randomUUID() })
      .catch(() => undefined);
  }, [open, tab]);
  useEffect(() => {
    if (!open) return;
    setInput((current) => {
      const workspacePaths = new Set(
        launchWorkspaces.map((workspace) => workspace.path),
      );
      const cwd = project && workspacePaths.has(project)
        ? project
        : workspacePaths.has(current.cwd)
          ? current.cwd
          : launchWorkspaces[0]?.path ?? "";
      const accounts = useSource ? [] : sessionLaunchAccounts(independentAccounts, current.agent);
      const accountId = useSource || (current.agent === "opencode" && current.accountId === undefined)
        ? undefined
        : accounts.some((account) => account.id === current.accountId)
          ? current.accountId
          : defaultSessionLaunchAccountId(independentAccounts, current.agent);
      if (cwd === current.cwd && accountId === current.accountId) return current;
      return { ...current, cwd, accountId, model: undefined, effort: undefined };
    });
  }, [launchWorkspaces, open, project, independentAccounts, useSource]);
  const supportsStructured = [
    "codex",
    "claude",
    "agy",
    "deepseek",
    "opencode",
    "pi",
  ].includes(input.agent);
  const supportsLaunchModels =
    !useSource &&
    !remoteId &&
    (selectedAccount?.capabilities?.modelSelection ?? true) &&
    (input.agent === "codex" ||
      input.agent === "claude" ||
      input.agent === "agy" ||
      input.agent === "deepseek" ||
      input.agent === "pi");
  useEffect(() => {
    if (!requiresStructured) return;
    setInput((current) => current.kind === "structured" ? current : { ...current, kind: "structured" });
  }, [requiresStructured]);
  useEffect(() => {
    if (!useSource || sourceState.loading || sourceState.sources.length === 0) return;
    setSourceSelection((current) => selectedSourceRoute(sourceState.sources, current, sourceRuntimeAgent) ? current : defaultSourceSelection(sourceState.sources, current, sourceRuntimeAgent));
  }, [sourceRuntimeAgent, sourceState.sources, sourceState.loading, useSource]);
  const {
    models: launchModels,
    loading: launchModelsLoading,
    error: launchModelsError,
    retry: retryLaunchModels,
  } = useLaunchModels({
    enabled: open && tab === "session" && supportsLaunchModels,
    agent: input.agent,
    accountId: input.accountId,
    model: input.model,
    effort: input.effort,
    cacheKeyExtra: input.kind,
    onResolved: (resolved, _catalog, meta) => {
      setInput((current) => {
        if (current.agent !== meta.agent || current.accountId !== meta.accountId) {
          return current;
        }
        return {
          ...current,
          model: resolved.model,
          effort: resolved.effort,
        };
      });
    },
    onError: (_message, meta) => {
      setInput((current) =>
        current.agent === meta.agent && current.accountId === meta.accountId
          ? { ...current, model: undefined, effort: undefined }
          : current,
      );
    },
  });
  const creationBlocker = choosingWorkspace
    ? t("请先完成工作区选择。", "Finish choosing a workspace first.")
    : remoteId
      ? !remoteTarget ? t("远程工作区不可用，请重新选择。", "This remote workspace is unavailable. Choose another workspace.") : undefined
      : !input.cwd
        ? t("请先选择或添加一个工作区。", "Choose or add a workspace first.")
        : !accountCanLaunch
          ? useSource
            ? sourceState.loading ? t("正在读取模型源…", "Loading model sources…") : t("请选择可用的模型源和模型。", "Choose an available model source and model.")
            : t("当前账号无法创建此类会话，请检查账号配置或切换会话类型。", "Check the account configuration or choose a supported session type.")
          : supportsLaunchModels && launchModelsLoading
            ? t("正在读取模型列表，请稍候…", "Loading the model list…") : undefined;
  const create = async (): Promise<void> => {
    if (remoteId) {
      if (!busyRef.current && remoteTarget) { onRemoteWorkspace(remoteTarget, true); onOpenChange(false); }
      return;
    }
    if (busyRef.current || creationBlocker) return;
    busyRef.current = true;
    setBusy(true);
    setError(undefined);
    try {
      let created: SessionInfo;
      if (useSource) {
        if (!sourceChoice || !sourceSelection) throw new Error(t("请选择有效的模型源和模型。", "Choose a valid model source and model."));
        const bound = await runModelSourceAction({ kind: "bind", sourceId: sourceChoice.source.id, routeId: sourceChoice.route.id, revision: sourceChoice.source.revision, ...(sourceSelection.credentialId ? { credentialId: sourceSelection.credentialId } : {}), agent: sourceRuntimeAgent });
        if (!bound.accountId) throw new Error(t("模型源没有返回会话绑定。", "The source did not return an account binding."));
        const routeEfforts = sourceChoice.route.protocol !== "openai_chat_completions" ? (sourceChoice.route.modelCapabilities?.supportedEfforts ?? []) : [];
        const sessionEffort = (input.effort && routeEfforts.some(level => level === input.effort) ? input.effort : undefined) ?? sourceChoice.route.defaultEffort;
        created = await window.prospero.createSession({ cwd: input.cwd, agent: sourceRuntimeAgent, accountId: bound.accountId, kind: selectedKind, approvalPolicy: selectedApprovalPolicy, ...(sessionEffort ? { effort: sessionEffort as SessionCreateInput["effort"] } : {}) });
        rememberSourceSelection({ sourceId: sourceChoice.source.id, routeId: sourceChoice.route.id, revision: sourceChoice.source.revision, ...(sourceSelection.credentialId ? { credentialId: sourceSelection.credentialId } : {}), agent: sourceRuntimeAgent });
      } else {
        created = await window.prospero.createSession({ ...input, kind: selectedKind, approvalPolicy: selectedApprovalPolicy, model: selectedAccount?.capabilities?.modelSelection === false ? undefined : input.model, effort: selectedAccount?.capabilities?.reasoningEffort === false ? undefined : input.effort });
        rememberSourceSelection(undefined);
      }
      if (botMode) {
        await window.prospero.renameSession(created.id, PROSPERO_BOT_TITLE).catch(() => undefined);
        try {
          localStorage.setItem(PROSPERO_BOT_SESSION_STORAGE_KEY, created.id);
        } catch {}
        created = { ...created, title: PROSPERO_BOT_TITLE, displayTitle: PROSPERO_BOT_TITLE };
      }
      onCreated(created);
      rememberLaunch(input.agent, selectedKind);
      onOpenChange(false);
    } catch (reason) {
      setError(reportError(reason));
    } finally {
      busyRef.current = false;
      setBusy(false);
    }
  };
  return (
    <Dialog open={open} onOpenChange={(next) => { if (next || (!busy && !choosingWorkspace)) onOpenChange(next); }}>
      <DialogContent
        className="new-session-dialog sm:max-w-2xl"
        showCloseButton={!busy && !choosingWorkspace}
        closeLabel={t("关闭", "Close")}
        initialFocus={tab === "session" ? workspaceSelectRef : undefined}
        aria-busy={busy || choosingWorkspace}
      >
        <DialogHeader>
          <DialogTitle>{tab === "workspace" ? t("添加工作区", "Add workspace") : botMode ? t("启动 Prospero Bot 主会话", "Start Prospero Bot Master Session") : t("新建会话", "New session")}</DialogTitle>
          <DialogDescription>{tab === "workspace" ? t("添加本机或远程文件夹，继续创建会话。", "Add a local or remote folder, then start a conversation.") : botMode ? t("选择驱动 Prospero Bot 全局主对话的 Agent 与模型（如 Codex Daybreak Blue 或 Claude），创建后可跨工作区派发子会话。", "Choose the agent and model for your Prospero Bot master chat; once started, it can dispatch child sessions across all workspaces.") : t("选择工作区、Agent 和模型。", "Choose a workspace, agent, and model.")}</DialogDescription>
        </DialogHeader>
        <Tabs className="create-dialog-tabs" value={tab} onValueChange={(value) => { if (!busy && !choosingWorkspace && (value === "session" || value === "workspace")) setTab(value); }}>
          <TabsList variant="line" aria-label={t("创建类型", "Create type")}>
            <TabsTrigger value="session" disabled={busy || choosingWorkspace}><MessageSquare />{t("新增会话", "New session")}</TabsTrigger>
            <TabsTrigger value="workspace" disabled={busy || choosingWorkspace}><FolderPlus />{t("新增工作区", "New workspace")}</TabsTrigger>
            {!botMode && onSwitchToSwarm && (
              <Button
                type="button"
                variant="ghost"
                size="sm"
                className="ml-auto h-7 gap-1.5 px-2.5 text-xs text-muted-foreground hover:text-foreground"
                disabled={busy || choosingWorkspace}
                onClick={() => {
                  const selectedWorkspacePath = remoteId ? undefined : input.cwd || undefined;
                  onOpenChange(false);
                  onSwitchToSwarm(selectedWorkspacePath);
                }}
              >
                <Boxes className="size-3.5" />
                <span>{t("新建 Swarm", "New Swarm")}</span>
              </Button>
            )}
          </TabsList>
          <TabsContent value="session" keepMounted className="create-dialog-panel">
        {error && (
          <Alert variant="destructive">
            <CircleAlert />
            <AlertTitle>
              {t("无法创建会话", "Unable to create session")}
            </AlertTitle>
            <AlertDescription>{error}</AlertDescription>
          </Alert>
        )}
        <fieldset className="session-create-fields" disabled={busy || choosingWorkspace}>
        <FieldGroup>
          <Field>
            <FieldLabel htmlFor="session-project">
              {t("工作区", "Workspace")}
            </FieldLabel>
            <NativeSelect
              ref={workspaceSelectRef}
              id="session-project"
              value={remoteId ?? input.cwd}
              disabled={busy}
              onChange={(event) => {
                const remoteWorkspace = remoteWorkspaces.find(workspace => workspace.id === event.target.value);
                setRemoteId(remoteWorkspace?.id);
                if (!remoteWorkspace) setInput({ ...input, cwd: event.target.value });
              }}
            >
              <NativeSelectOption value="" disabled>
                {t("选择工作区", "Choose workspace")}
              </NativeSelectOption>
              <NativeSelectOptGroup label={t("项目", "Projects")}>
                {launchWorkspaces
                  .filter((workspace) => workspace.kind === "project")
                  .map((workspace) => (
                    <NativeSelectOption value={workspace.path} key={workspace.path}>
                      {workspace.label}
                    </NativeSelectOption>
                  ))}
              </NativeSelectOptGroup>
              {launchWorkspaces.some((workspace) => workspace.kind === "worktree") && (
                <NativeSelectOptGroup label="Worktrees">
                  {launchWorkspaces
                    .filter((workspace) => workspace.kind === "worktree")
                    .map((workspace) => (
                      <NativeSelectOption value={workspace.path} key={workspace.path}>
                        {workspace.label}
                      </NativeSelectOption>
                    ))}
                </NativeSelectOptGroup>
              )}
              {remoteWorkspaces.length > 0 && <NativeSelectOptGroup label={t("远程工作区", "Remote workspaces")}>{remoteWorkspaces.map(workspace => <NativeSelectOption key={workspace.id} value={workspace.id}>{workspace.name} · {workspace.hostName}</NativeSelectOption>)}</NativeSelectOptGroup>}
            </NativeSelect>
            {launchWorkspaces.length === 0 && remoteWorkspaces.length === 0 && (
              <Button variant="outline" size="sm" className="w-fit" disabled={busy || choosingWorkspace} onClick={() => setTab("workspace")}>
                {choosingWorkspace ? <Spinner data-icon="inline-start" /> : <FolderPlus data-icon="inline-start" />}
                {choosingWorkspace ? t("正在选择…", "Choosing…") : t("添加第一个工作区", "Add your first workspace")}
              </Button>
            )}
            <FieldDescription className="truncate" title={remoteTarget?.cwd ?? selectedWorkspace?.detail}>
              {remoteTarget ? `${remoteTarget.hostName} · ${remoteTarget.cwd}` : launchWorkspaces.length === 0
                ? t("选择一个本地项目后即可在此创建会话。", "Choose a local project to create a session here.")
                : selectedWorkspace?.kind === "worktree"
                ? t("编排 worktree · 会话会直接在隔离分支中运行。", "Orchestration worktree · the session runs directly on the isolated branch.")
                : selectedWorkspace?.detail ?? input.cwd}
            </FieldDescription>
          </Field>
          {remoteId ? <p className="workspace-picker-hint">{t("在远程电脑的此目录新建交互式 Shell，可运行远端已安装的 codex、claude 等 CLI。不会使用本机账号或本机模型配置。", "Create an interactive Shell in this folder on the remote computer, where you can run its installed codex, claude or other CLI. Local accounts and model settings are not used.")}</p> : <>
          <div className="grid gap-4 sm:grid-cols-2">
            <Field>
              <FieldLabel htmlFor="session-agent">Agent</FieldLabel>
              <NativeSelect
                id="session-agent"
                value={useSource ? sourceRuntimeAgent : input.agent}
                disabled={busy}
                onChange={(event) => {
                  const agent = event.target
                    .value as SessionCreateInput["agent"];
                  const nextAccounts = sessionLaunchAccounts(independentAccounts, agent);
                  const supportsModelSource = agent === "codex" || agent === "claude" || agent === "opencode" || agent === "pi" || agent === "agy";
                  if (!supportsModelSource) {
                    setUseSource(false);
                  } else if (agent === "pi" && nextAccounts.length === 0 && sourceSupported) {
                    setUseSource(true);
                  }
                  setInput({
                    ...input,
                    agent,
                    accountId: defaultSessionLaunchAccountId(
                      independentAccounts,
                      agent,
                    ),
                    model: undefined,
                    effort: undefined,
                    kind: rememberedLaunchKind(agent),
                    ...(agent === "opencode" && rememberedLaunchKind(agent) === "pty" ? { accountId: undefined } : {}),
                  });
                }}
              >
                <NativeSelectOption value="codex">Codex</NativeSelectOption>
                <NativeSelectOption value="claude">Claude</NativeSelectOption>
                <NativeSelectOption value="agy">Antigravity (agy)</NativeSelectOption>
                <NativeSelectOption value="pi">Pi</NativeSelectOption>
                <NativeSelectOption value="opencode">OpenCode</NativeSelectOption>
                <NativeSelectOption value="deepseek">DeepSeek</NativeSelectOption>
                <NativeSelectOption value="grok">Grok</NativeSelectOption>
                <NativeSelectOption value="trae">Trae</NativeSelectOption>
                <NativeSelectOption value="shell">Shell</NativeSelectOption>
              </NativeSelect>
              <FieldDescription>{t("选择负责执行代码和工具操作的 Agent。", "Choose the agent that runs code and tools.")}</FieldDescription>
            </Field>
            <Field>
              <FieldLabel htmlFor="session-kind">
                {t("会话类型", "Session type")}
              </FieldLabel>
              <NativeSelect
                id="session-kind"
                value={selectedKind}
                disabled={busy || (useSource && sourceChoice?.route.protocol === "openai_chat_completions" && sourceRuntimeAgent !== "pi" && sourceRuntimeAgent !== "agy")}
                onChange={(event) => {
                  const kind = event.target.value as SessionCreateInput["kind"];
                  setInput({
                    ...input,
                    kind,
                    ...(!useSource && kind === "pty" && input.agent !== "pi" && input.agent !== "agy"
                      ? { model: undefined, effort: undefined }
                      : {}),
                  });
                }}
              >
                <NativeSelectOption
                  value="structured"
                  disabled={!useSource && (!supportsStructured || (input.agent === "opencode" && !selectedAccount) || selectedAccount?.capabilities?.sessionKinds.includes("structured") === false)}
                >
                  {t("对话", "Conversation")}
                </NativeSelectOption>
                <NativeSelectOption value="pty" disabled={!useSource && (input.agent === "deepseek" || selectedAccount?.capabilities?.sessionKinds.includes("pty") === false || requiresStructured)}>
                  {t("终端 (Agent TUI)", "Agent TUI · Terminal")}
                </NativeSelectOption>
              </NativeSelect>
              {!useSource && requiresStructured && <FieldDescription>{t("当前账号仅支持对话会话。", "This account supports conversation sessions only.")}</FieldDescription>}
            </Field>
          </div>
          {(input.agent === "codex" || input.agent === "claude" || input.agent === "agy" || input.agent === "opencode" || input.agent === "pi" || input.agent === "deepseek") && (
            <div className="session-auth-card">
              <div className="session-auth-card-head">
                <span className="session-auth-card-title">{t("模型与认证来源", "Model & authentication source")}</span>
                <Button className="session-configure-accounts w-fit h-7 px-2 text-xs" variant="ghost" size="sm" onClick={() => onConfigureAccounts({ input: { ...input, approvalPolicy: selectedApprovalPolicy }, useSource, sourceSelection })}>
                  <Settings />{t("管理订阅与模型源", "Manage subscriptions & model sources")}
                </Button>
              </div>
              {(input.agent === "codex" || input.agent === "claude" || input.agent === "agy" || input.agent === "opencode" || input.agent === "pi") && (
                <div className="model-source-session-mode" role="group" aria-label={t("模型连接方式", "Model connection")}>
                  <Button data-liquid-glass="tab" variant={!useSource ? "secondary" : "ghost"} aria-pressed={!useSource} disabled={busy} onClick={() => setUseSource(false)}>
                    {t("订阅登录态", "Subscription login")}{launchAccounts.length > 0 ? ` (${launchAccounts.length})` : ""}
                  </Button>
                  <Button data-liquid-glass="tab" variant={useSource ? "secondary" : "ghost"} aria-pressed={useSource} disabled={busy || !sourceSupported} onClick={() => setUseSource(true)}>
                    {t("API 模型源", "API model source")}
                  </Button>
                </div>
              )}
              {useSource ? (
                <Suspense fallback={null}>
                  <SourceSelector sources={sourceState.sources} loading={sourceState.loading} error={sourceState.error} value={sourceSelection} agent={sourceRuntimeAgent} effort={input.effort} onEffortChange={effort => setInput({ ...input, effort: effort as SessionCreateInput["effort"] })} onChange={setSourceSelection} onRefresh={() => void sourceState.refresh()} disabled={busy} />
                </Suspense>
              ) : (
                <>
                  {(input.agent === "codex" || input.agent === "claude" || input.agent === "agy" || input.agent === "opencode" || input.agent === "pi") && (
                    <Field>
                      <FieldLabel htmlFor="session-account">
                        {t("订阅账号", "Subscription account")}
                      </FieldLabel>
                      <NativeSelect
                        id="session-account"
                        value={input.accountId ?? ""}
                        onChange={(event) =>
                          setInput({
                            ...input,
                            accountId: event.target.value || undefined,
                            ...(input.agent === "opencode" ? { kind: event.target.value ? "structured" as const : "pty" as const } : {}),
                            model: undefined,
                            effort: undefined,
                          })
                        }
                      >
                        {input.agent === "opencode" && <NativeSelectOption value="">{t("本机 OpenCode CLI", "Local OpenCode CLI")}</NativeSelectOption>}
                        {input.agent !== "opencode" && launchAccounts.length === 0 && (
                          <NativeSelectOption value="" disabled>
                            {t("没有可用订阅账号（可切换到上方 API 模型源）", "No subscription accounts (switch to API model source above)")}
                          </NativeSelectOption>
                        )}
                        {launchAccounts.map((account) => (
                          <NativeSelectOption value={account.id} key={account.id}>
                            {account.name}
                            {account.isDefault ? t("（默认）", " (default)") : ""}
                          </NativeSelectOption>
                        ))}
                      </NativeSelect>
                      <FieldDescription>
                        {selectedAccount
                          ? selectedAccount.apiProfileError ?? (selectedAccount.apiProfile ? `${t("模型", "Model")} · ${text(selectedAccount.apiProfile["model"])}` : `● ${status(selectedAccount.status)}${input.agent === "agy" ? ` · ${t("专属使用本机 Antigravity 订阅", "Exclusively uses local Antigravity subscription")}` : ""}`)
                          : input.agent === "opencode" ? t("使用本机 OpenCode 的登录和模型配置。", "Use the local OpenCode login and model configuration.") : t("在“账号与模型源”页面的订阅管理中添加或登录官方订阅。", "Add or sign in to a subscription from Accounts & model sources.")}
                      </FieldDescription>
                    </Field>
                  )}
                  {supportsLaunchModels && (
                    <LaunchModelFields
                      agent={input.agent}
                      models={launchModels}
                      model={input.model}
                      effort={input.effort}
                      loading={launchModelsLoading}
                      disabled={busy}
                      effortDisabled={selectedAccount?.capabilities?.reasoningEffort === false}
                      error={launchModelsError}
                      onRetry={retryLaunchModels}
                      modelSelectId="session-model"
                      effortSelectId="session-effort"
                      alwaysShowModelField
                      showDescriptions
                      showEmptyEffortPlaceholder
                      onModelChange={(modelId, nextEffort) =>
                        setInput({ ...input, model: modelId, effort: nextEffort })
                      }
                      onEffortChange={(nextEffort) =>
                        setInput({ ...input, effort: nextEffort })
                      }
                    />
                  )}
                </>
              )}
            </div>
          )}
          <Field>
            <FieldLabel htmlFor="session-approval">
              {t("操作确认", "Action approval")}
            </FieldLabel>
            <NativeSelect
              id="session-approval"
              value={selectedApprovalPolicy}
              disabled={!supportsApprovalPolicy}
              onChange={(event) => {
                const policy = event.target.value as SessionCreateInput["approvalPolicy"];
                if (managedAgentTerminal) setTerminalApprovalPolicy(policy);
                else setInput({ ...input, approvalPolicy: policy });
              }}
            >
              <NativeSelectOption value="strict">{t("严格确认（全操作审批）", "Strict (approve all)")}</NativeSelectOption>
              <NativeSelectOption value="standard">{t("分级审批（只读免批 · 高危才批）", "Tiered (auto-allow read-only)")}</NativeSelectOption>
              <NativeSelectOption value="yolo">{t("自动批准（高风险）", "Auto-approve (high risk)")}</NativeSelectOption>
            </NativeSelect>
            <FieldDescription>
              {!supportsApprovalPolicy ? t("此终端的操作确认由 CLI 自身配置管理。", "This terminal uses the CLI's own approval configuration.") : selectedApprovalPolicy === "strict"
                ? t("严格确认所有工具与命令执行（含只读操作）。", "Ask before every tool and command, including read-only actions.")
                : selectedApprovalPolicy === "yolo"
                  ? managedAgentTerminal ? t("终端默认免审批；Codex 同时关闭沙箱。", "Terminal sessions bypass approvals by default; Codex also disables its sandbox.") : t("高风险：自动批准所有操作，仅用于可信工作区。", "High risk: approve all operations automatically; use only in trusted workspaces.")
                  : t("工作区只读操作自动放行，写入文件、变更状态、敏感路径或高危命令前请求确认。", "Auto-allow safe read-only workspace actions; ask before edits, mutations, sensitive paths, or high-risk commands.")}
            </FieldDescription>
          </Field>
          </>}
        </FieldGroup>
        </fieldset>
        <DialogFooter>
          {(busy || creationBlocker) && <p id="session-create-status" className="session-create-status" role="status">{busy ? t("正在创建会话，请稍候…", "Creating your session…") : creationBlocker}</p>}
          <Button variant="outline" disabled={busy || choosingWorkspace} onClick={() => onOpenChange(false)}>
            {t("取消", "Cancel")}
          </Button>
          <Button
            aria-busy={busy}
            aria-describedby={busy || creationBlocker ? "session-create-status" : undefined}
            disabled={busy || Boolean(creationBlocker)}
            onClick={() => void create()}
          >
            {busy ? (
              <Spinner data-icon="inline-start" />
            ) : (
              <Plus data-icon="inline-start" />
            )}
            {busy ? t("正在创建", "Creating") : remoteId ? t("创建远程 Shell", "Create remote Shell") : t("创建会话", "Create session")}
          </Button>
        </DialogFooter>
          </TabsContent>
          <TabsContent value="workspace" className="create-dialog-panel">
            <Suspense fallback={null}>
              <WorkspacePicker onBusyChange={setChoosingWorkspace} onClose={() => onOpenChange(false)} onLocalAdded={(cwd) => { setRemoteId(undefined); setInput((current) => ({ ...current, cwd })); setTab("session"); }} onRemoteAdded={(workspace) => { onRemoteWorkspace(workspace); setRemoteId(workspace.id); setTab("session"); }} onManageHosts={() => { onOpenChange(false); onManageHosts(); }} />
            </Suspense>
          </TabsContent>
        </Tabs>
      </DialogContent>
    </Dialog>
  );
}

function CommandDialog({
  open,
  onOpenChange,
  mode,
  snapshot,
  onView,
  onOpenSession,
  onNewSession,
  onNewSwarm,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  mode: "command" | "quick";
  snapshot: DesktopSnapshot;
  onView: (view: View) => void;
  onOpenSession: (id: string) => void;
  onNewSession: (project?: string) => void;
  onNewSwarm: () => void;
}) {
  const { status, t } = useLocale();
  const [query, setQuery] = useState("");
  const [activeOption, setActiveOption] = useState(0);
  const resultsRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) setQuery("");
    setActiveOption(0);
  }, [open]);
  useEffect(() => setActiveOption(0), [mode, query]);
  const recentSessionByProject = useMemo(() => {
    const recent = new Map<string, SessionInfo>();
    for (const session of sortSidebarSessions(
      snapshot.daemon.sessions,
      undefined,
      snapshot.pinnedSessionIds,
      snapshot.unreadSessionIds,
    )) {
      const project = projectForSession(snapshot.projects, session);
      if (project && !recent.has(project)) recent.set(project, session);
    }
    return recent;
  }, [
    snapshot.daemon.sessions,
    snapshot.pinnedSessionIds,
    snapshot.projects,
    snapshot.unreadSessionIds,
  ]);
  const actions = [
    {
      key: "view:workspaces",
      label: t(`打开${navLabel("workspaces", t)}`, `Open ${navLabel("workspaces", t)}`),
      detail: t("导航", "Navigation"),
      icon: FolderKanban,
      run: () => onView("workspaces"),
    },
    ...resourceNav.map((item) => ({
      key: `view:${item.id}`,
      label: t(`打开${navLabel(item.id, t)}`, `Open ${navLabel(item.id, t)}`),
      detail: t("导航", "Navigation"),
      icon: item.icon,
      run: () => onView(item.id),
    })),
    {
      key: "view:settings",
      label: t("打开设置", "Open Settings"),
      detail: t("导航", "Navigation"),
      icon: Settings,
      run: () => onView("settings" as const),
    },
    {
      key: "action:new",
      label: t("新建会话", "New Session"),
      detail: t("动作", "Action"),
      icon: Plus,
      run: onNewSession,
    },
    {
      key: "action:new-swarm",
      label: t("新建 Swarm (/swarm)", "New Swarm (/swarm)"),
      detail: t("Swarm 协同", "Swarm"),
      icon: Boxes,
      run: onNewSwarm,
    },
  ];
  const quick = [
    ...snapshot.projects.map((project) => {
      const recent = recentSessionByProject.get(project);
      return {
        key: `project:${project}`,
        label: project.split(/[\\/]/).filter(Boolean).at(-1) ?? project,
        detail: shortPath(project),
        icon: FolderKanban,
        run: () => recent ? onOpenSession(recent.id) : onNewSession(project),
      };
    }),
    ...snapshot.daemon.sessions.map((session) => ({
      key: `session:${session.id}`,
      label: sessionLabel(session),
      detail: `${session.agent} · ${shortPath(session.cwd)}`,
      icon: session.kind === "pty" ? SquareTerminal : MessageSquare,
      run: () => onOpenSession(session.id),
    })),
  ];
  const matches = (items: typeof actions | typeof quick) => items.filter((item) =>
    `${item.label} ${item.detail}`
      .toLocaleLowerCase()
      .includes(query.toLocaleLowerCase()),
  );
  const commandSessions = query.trim()
    ? filterSessionsByQuery(
        sortSidebarSessions(
          snapshot.daemon.sessions,
          undefined,
          snapshot.pinnedSessionIds,
          snapshot.unreadSessionIds,
        ),
        query,
        12,
      ).map((session) => ({
        key: `session:${session.id}`,
        label: sessionLabel(session),
        detail: `${session.agent} · ${status(session.status)} · ${shortPath(session.cwd)}`,
        icon: session.kind === "pty" ? SquareTerminal : MessageSquare,
        run: () => onOpenSession(session.id),
      }))
    : [];
  const allOptions = mode === "command"
    ? [...matches(actions), ...commandSessions]
    : matches(quick);
  const options = allOptions.slice(0, COMMAND_RESULT_LIMIT);
  const hiddenOptionCount = allOptions.length - options.length;
  useEffect(() => {
    setActiveOption((current) =>
      Math.min(current, Math.max(0, options.length - 1)),
    );
  }, [options.length]);
  useEffect(() => {
    resultsRef.current
      ?.querySelector('[data-active="true"]')
      ?.scrollIntoView({ block: "nearest" });
  }, [activeOption]);
  const runOption = (index: number): void => {
    const item = options[index];
    if (!item) return;
    item.run();
    onOpenChange(false);
  };
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="command-dialog sm:max-w-xl" showCloseButton={false}>
        <DialogHeader className="sr-only">
          <DialogTitle>
            {mode === "command"
              ? t("指挥中心", "Command Center")
              : t("快速打开", "Quick Open")}
          </DialogTitle>
          <DialogDescription>
            {mode === "command"
              ? t("执行 Prospero 动作", "Run a Prospero action")
              : t(
                  "快速打开工作区、会话或任务",
                  "Open a workspace, session, or task",
                )}
          </DialogDescription>
        </DialogHeader>
        <InputGroup className="command-search">
          <InputGroupAddon>
            <Search aria-hidden="true" />
          </InputGroupAddon>
          <InputGroupInput
            autoFocus
            maxLength={SEARCH_QUERY_MAX_LENGTH}
            role="combobox"
            aria-label={
              mode === "command"
                ? t("搜索会话或命令", "Search sessions or commands")
                : t("快速打开工作区或会话", "Quickly open a workspace or session")
            }
            aria-controls="command-results"
            aria-describedby="command-results-summary"
            aria-expanded={open}
            aria-autocomplete="list"
            aria-haspopup="listbox"
            aria-activedescendant={
              options.length > 0
                ? `command-option-${String(activeOption)}`
                : undefined
            }
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            onKeyDown={(event) => {
              if (event.nativeEvent.isComposing) return;
              if (event.key === "ArrowDown") {
                event.preventDefault();
                setActiveOption((current) =>
                  options.length === 0 ? 0 : (current + 1) % options.length,
                );
              } else if (event.key === "ArrowUp") {
                event.preventDefault();
                setActiveOption((current) =>
                  options.length === 0
                    ? 0
                    : (current - 1 + options.length) % options.length,
                );
              } else if (event.key === "Enter" && options.length > 0) {
                event.preventDefault();
                runOption(activeOption);
              }
            }}
            placeholder={
              mode === "command"
                ? t("搜索会话或输入命令…", "Search sessions or type a command…")
                : t(
                    "打开工作区、会话或任务…",
                    "Open workspace, session, or task…",
                  )
            }
          />
          <InputGroupAddon align="inline-end">
            <kbd>Esc</kbd>
          </InputGroupAddon>
        </InputGroup>
        <div id="command-results-summary" className="command-results-summary" role="status" aria-live="polite">
          {allOptions.length === 0
            ? t("没有匹配结果", "No matching results")
            : hiddenOptionCount > 0
              ? t(
                  `显示前 ${String(options.length)} 项，共 ${String(allOptions.length)} 项；继续输入可缩小范围`,
                  `Showing the first ${String(options.length)} of ${String(allOptions.length)} results; type more to narrow the list`,
                )
              : t(`${String(options.length)} 项结果`, `${String(options.length)} results`)}
        </div>
        <div
          id="command-results"
          className="command-results"
          role="listbox"
          tabIndex={-1}
          aria-label={mode === "command" ? t("命令结果", "Command results") : t("快速打开结果", "Quick Open results")}
          ref={resultsRef}
        >
          {options.map((item, index) => (
            <Button
              variant="ghost"
              key={item.key}
              id={`command-option-${String(index)}`}
              role="option"
              tabIndex={-1}
              aria-selected={index === activeOption}
              aria-posinset={index + 1}
              aria-setsize={allOptions.length}
              data-active={index === activeOption ? "true" : undefined}
              onMouseEnter={() => setActiveOption(index)}
              onClick={() => runOption(index)}
            >
              <item.icon data-icon="inline-start" />
              <span>
                <strong>{item.label}</strong>
                <small>{item.detail}</small>
              </span>
              <ChevronRight data-icon="inline-end" />
            </Button>
          ))}
          {options.length === 0 && <p aria-hidden="true">{t("没有匹配结果", "No matching results")}</p>}
        </div>
      </DialogContent>
    </Dialog>
  );
}

export function App({ snapshot }: { snapshot: DesktopSnapshot }) {
  const { t } = useLocale();
  useEffect(() => {
    if (snapshot.daemon.lastError) notify({ kind: "error", title: t("本地服务异常", "Local service error"), message: snapshot.daemon.lastError });
  }, [snapshot.daemon.lastError, t]);
  const snapshotRef = useRef(snapshot);
  snapshotRef.current = snapshot;
  const [view, setView] = useState<View>(readStoredView);
  const remote = useRemoteWorkspaces();
  const [createTab, setCreateTab] = useState<"session" | "workspace">("session");
  const [activeRemoteId, setActiveRemoteId] = useState<string | undefined>(() => {
    try { return localStorage.getItem("prospero.activeRemoteWorkspace") || undefined; } catch { return undefined; }
  });
  const [remoteSessionRequest, setRemoteSessionRequest] = useState(0);
  const activeRemote = remote.workspaces.find(workspace => workspace.id === activeRemoteId);
  const openRemoteWorkspace = useCallback((workspace: RemoteWorkspace, newSession = false) => {
    remote.upsert(workspace);
    setSelectedSwarmId(undefined);
    setRemoteSessionRequest(request => activeRemoteId === workspace.id ? request + (newSession ? 1 : 0) : newSession ? 1 : 0);
    setActiveRemoteId(workspace.id);
    setView("workspaces");
  }, [activeRemoteId, remote.upsert]);
  const openAddWorkspace = useCallback(() => { setInitialSessionDraft(undefined); setCreateTab("workspace"); setNewSessionOpen(true); }, []);
  useEffect(() => {
    if (view !== "workspaces") { setActiveRemoteId(undefined); setRemoteSessionRequest(0); }
  }, [view]);
  useEffect(() => {
    if (remote.ready && activeRemoteId && !activeRemote) setActiveRemoteId(undefined);
  }, [activeRemote, activeRemoteId, remote.ready]);
  useEffect(() => {
    try {
      if (activeRemoteId) localStorage.setItem("prospero.activeRemoteWorkspace", activeRemoteId);
      else localStorage.removeItem("prospero.activeRemoteWorkspace");
    } catch {}
  }, [activeRemoteId]);
  const [focusedSessionId, setFocusedSessionId] = useState<string>();
  const [hydratedSessions, setHydratedSessions] = useState<SessionInfo[]>([]);
  const [openIds, setOpenIds] = useState<string[]>(() => {
    try {
      const stored = JSON.parse(
        localStorage.getItem(OPEN_SESSIONS_STORAGE_KEY) || "[]",
      ) as unknown;
      const ids = Array.isArray(stored)
        ? stored.filter((value): value is string => typeof value === "string")
        : [];
      const active = readStoredActiveSession();
      return restoredSessionIds(ids, active);
    } catch {
      return [];
    }
  });
  const [activeId, setActiveId] = useState<string | undefined>(
    readStoredActiveSession,
  );
  const [botSessionId, setBotSessionId] = useState<string | undefined>(() => {
    try {
      return localStorage.getItem(PROSPERO_BOT_SESSION_STORAGE_KEY) || undefined;
    } catch {
      return undefined;
    }
  });
  const restoredOpenIds = useRef(
    [...new Set([...openIds, ...(activeId ? [activeId] : []), ...(botSessionId ? [botSessionId] : [])])],
  );
  const [restoredSessionsReady, setRestoredSessionsReady] = useState(
    restoredOpenIds.current.length === 0,
  );
  const [sessionRestoreAttempt, setSessionRestoreAttempt] = useState(0);
  const [newSessionOpen, setNewSessionOpen] = useState(false);
  const [pendingSessionDraft, setPendingSessionDraft] = useState<SessionCreateDraft>();
  const [initialSessionDraft, setInitialSessionDraft] = useState<SessionCreateDraft>();
  const [newSessionProject, setNewSessionProject] = useState<string>();
  const [newSessionSource, setNewSessionSource] = useState<SourceSelection>();
  const readyAccountCount = useMemo(
    () => snapshot.accounts.filter((account) => account["status"] === "ready" || account["status"] === "signed_in").length,
    [snapshot.accounts],
  );
  const previousAccountCountRef = useRef(snapshot.accounts.length);
  const previousReadyAccountCountRef = useRef(readyAccountCount);
  useEffect(() => {
    const accountAdded = snapshot.accounts.length > previousAccountCountRef.current;
    const accountBecameReady = readyAccountCount > previousReadyAccountCountRef.current;
    previousAccountCountRef.current = snapshot.accounts.length;
    previousReadyAccountCountRef.current = readyAccountCount;
    if (!pendingSessionDraft || (!accountAdded && !accountBecameReady)) return;
    setInitialSessionDraft(pendingSessionDraft);
    setNewSessionProject(pendingSessionDraft.input.cwd);
    setNewSessionSource(undefined);
    setCreateTab("session");
    setPendingSessionDraft(undefined);
    setNewSessionOpen(true);
  }, [pendingSessionDraft, readyAccountCount, snapshot.accounts.length]);
  const [editingProject, setEditingProject] = useState<string>();
  const [editingSession, setEditingSession] = useState<string>();
  const [sessionActionError, setSessionActionError] = useState<string>();
  const [sidebarPreference] = useState(readSidebarOpenPreference);
  const startsWithCompactSidebar =
    window.innerWidth <= SIDEBAR_COLLAPSE_WIDTH;
  const [sidebarOpen, setSidebarOpen] = useState(
    () => startsWithCompactSidebar ? false : sidebarPreference ?? true,
  );
  const sidebarOpenRef = useRef(sidebarOpen);
  const sidebarPreferenceRef = useRef(sidebarPreference);
  const [launcher, setLauncher] = useState<"command" | "quick">();
  const sessionSnapshot = useMemo(() => {
    if (hydratedSessions.length === 0) return snapshot;
    const validHydrated = hydratedSessions.filter((session) => Boolean(session && typeof session.id === "string" && session.id));
    if (validHydrated.length === 0) return snapshot;
    const hydratedById = new Map(validHydrated.map((session) => [session.id, session]));
    const liveIds = new Set(snapshot.daemon.sessions.map((session) => session.id));
    const mergedLive = snapshot.daemon.sessions.map((session) => {
      const hydrated = hydratedById.get(session.id);
      if (!hydrated) return session;
      return {
        ...session,
        ...(!session.title && hydrated.title ? { title: hydrated.title } : {}),
        ...(!session.displayTitle && hydrated.displayTitle ? { displayTitle: hydrated.displayTitle } : {}),
        ...(hydrated.model ? { model: hydrated.model } : {}),
        ...(hydrated.effort ? { effort: hydrated.effort } : {}),
      };
    });
    const historical = validHydrated.filter(
      (session) => !liveIds.has(session.id),
    );
    return {
      ...snapshot,
      daemon: {
        ...snapshot.daemon,
        sessions: historical.length > 0 ? [...mergedLive, ...historical] : mergedLive,
      },
    };
  }, [hydratedSessions, snapshot]);
  const validOpenIds = useMemo(
    () => validOpenSessionIds(openIds, sessionSnapshot.daemon.sessions),
    [openIds, sessionSnapshot.daemon.sessions],
  );
  const syncedDaemonTabRevisions = useRef<Record<string, number>>({});
  useEffect(() => {
    const workspaceTabs = snapshot.daemon.workspaceTabs;
    if (!workspaceTabs) return;
    const newlyDiscoveredIds: string[] = [];
    let preferredActiveId: string | undefined;
    let latestUpdatedAt = -1;
    for (const [workspace, entry] of Object.entries(workspaceTabs)) {
      const previousRevision = syncedDaemonTabRevisions.current[workspace] ?? 0;
      if (entry.revision <= previousRevision) continue;
      syncedDaemonTabRevisions.current[workspace] = entry.revision;
      for (const id of entry.openSessionIds) {
        if (id === botSessionId) continue;
        if (!newlyDiscoveredIds.includes(id)) newlyDiscoveredIds.push(id);
      }
      if (entry.activeSessionId && entry.updatedAt > latestUpdatedAt) {
        latestUpdatedAt = entry.updatedAt;
        preferredActiveId = entry.activeSessionId;
      }
    }
    if (newlyDiscoveredIds.length > 0) {
      setOpenIds((current) => {
        const missing = newlyDiscoveredIds.filter((id) => !current.includes(id));
        return missing.length > 0 ? [...current, ...missing] : current;
      });
    }
    if (preferredActiveId) {
      setActiveId((current) => current ?? preferredActiveId);
    }
  }, [botSessionId, snapshot.daemon.workspaceTabs]);
  const persistWorkspaceTabs = useCallback((workspace: string | undefined, allOpenIds: readonly string[], currentActiveId: string | undefined): void => {
    if (!workspace || !window.prospero.setWorkspaceTabs || !snapshotRef.current.daemon.running) return;
    const sessionsById = new Map(sessionSnapshot.daemon.sessions.map((item) => [item.id, item]));
    const workspaceOpenIds = allOpenIds.filter((id) => {
      const candidate = sessionsById.get(id);
      return candidate && (projectForSession(snapshotRef.current.projects, candidate) ?? candidate.cwd) === workspace;
    });
    const activeInWorkspace = currentActiveId && workspaceOpenIds.includes(currentActiveId)
      ? currentActiveId
      : workspaceOpenIds[0];
    void window.prospero.setWorkspaceTabs({
      workspace,
      openSessionIds: workspaceOpenIds,
      ...(activeInWorkspace ? { activeSessionId: activeInWorkspace } : {}),
    }).catch(() => undefined);
  }, [sessionSnapshot.daemon.sessions]);
  useEffect(() => {
    if (snapshot.daemon.sessions.length === 0) return;
    const trackedIds = new Set([...(activeId ? [activeId] : []), ...(botSessionId ? [botSessionId] : []), ...openIds]);
    if (trackedIds.size === 0) return;
    const liveTracked = snapshot.daemon.sessions.filter((session) => trackedIds.has(session.id));
    if (liveTracked.length === 0) return;
    setHydratedSessions((current) => {
      const currentById = new Map(current.map((item) => [item.id, item]));
      let changed = false;
      for (const session of liveTracked) {
        const existing = currentById.get(session.id);
        if (!existing || existing.status !== session.status || existing.title !== session.title || existing.displayTitle !== session.displayTitle || (!session.title && !session.displayTitle && existing.preview !== session.preview) || existing.model !== session.model || existing.effort !== session.effort || existing.terminalMode !== session.terminalMode) {
          changed = true;
          break;
        }
      }
      if (!changed) return current;
      const updatedIds = new Set(liveTracked.map((item) => item.id));
      return [...liveTracked, ...current.filter((item) => !updatedIds.has(item.id))].slice(0, HYDRATED_SESSION_CACHE_LIMIT);
    });
  }, [activeId, botSessionId, openIds, snapshot.daemon.sessions]);
  const openMetadataKey = [...new Set([...(activeId ? [activeId] : []), ...(botSessionId ? [botSessionId] : []), ...openIds])].slice(0, 100).join("|");
  useEffect(() => {
    if (!snapshot.daemon.metadataRevision || !openMetadataKey || !snapshot.daemon.running) return;
    const liveIds = new Set(snapshotRef.current.daemon.sessions.map(session => session.id));
    const missingIds = openMetadataKey.split("|").filter(id => id && !liveIds.has(id));
    if (missingIds.length === 0) return;
    let cancelled = false;
    void window.prospero.listSessions({ ids: missingIds, limit: 100 }).then(page => {
      if (cancelled || page.items.length === 0) return;
      const returnedIds = new Set(page.items.map(item => item.id));
      setHydratedSessions(current => [...page.items, ...current.filter(item => !returnedIds.has(item.id))].slice(0, HYDRATED_SESSION_CACHE_LIMIT));
    }).catch(() => {});
    return () => { cancelled = true; };
  }, [openMetadataKey, snapshot.daemon.metadataRevision, snapshot.daemon.running]);
  useSessionUnread(sessionSnapshot.daemon.sessions, snapshot.unreadSessionIds, view === "workspaces" && !activeRemote ? focusedSessionId ?? activeId : undefined);
  const accountUsageKey = snapshot.accounts
    .map((account) => `${text(account["id"])}:${text(account["status"])}`)
    .join("|");
  useEffect(() => {
    if (restoredSessionsReady) return;
    let retryTimer: number | undefined;
    const ids = restoredOpenIds.current.slice(0, 100);
    if (ids.length === 0) {
      setRestoredSessionsReady(true);
      return;
    }
    const liveIds = new Set(snapshotRef.current.daemon.sessions.map((session) => session.id));
    const missingIds = ids.filter((id) => !liveIds.has(id));
    if (missingIds.length === 0) {
      setRestoredSessionsReady(true);
      return;
    }
    if (!snapshot.daemon.running) return;
    let cancelled = false;
    void window.prospero.listSessions({ ids: missingIds, limit: 100 })
      .then((page) => {
        if (cancelled) return;
        setHydratedSessions((current) => [
          ...page.items,
          ...current.filter((session) => !page.items.some((item) => item.id === session.id)),
        ].slice(0, HYDRATED_SESSION_CACHE_LIMIT));
        const available = new Set([
          ...snapshotRef.current.daemon.sessions.map((session) => session.id),
          ...page.items.map((session) => session.id),
        ]);
        for (const id of missingIds) {
          if (!available.has(id)) void window.prospero.forgetMissingSession(id).catch(() => undefined);
        }
        const restored = new Set(ids);
        setOpenIds((current) =>
          current.filter((id) => !restored.has(id) || available.has(id)),
        );
        setRestoredSessionsReady(true);
      })
      .catch(() => {
        if (cancelled) return;
        const delay = sessionRestoreRetryDelay(sessionRestoreAttempt);
        if (delay === undefined) {
          setRestoredSessionsReady(true);
          return;
        }
        retryTimer = window.setTimeout(
          () => setSessionRestoreAttempt((current) => current + 1),
          delay,
        );
      });
    return () => {
      cancelled = true;
      if (retryTimer !== undefined) window.clearTimeout(retryTimer);
    };
  }, [restoredSessionsReady, sessionRestoreAttempt, snapshot.daemon.running]);
  useEffect(() => {
    if (!restoredSessionsReady || !snapshot.daemon.running) return;
    try {
      localStorage.setItem(
        OPEN_SESSIONS_STORAGE_KEY,
        JSON.stringify(validOpenIds),
      );
    } catch {}
  }, [restoredSessionsReady, snapshot.daemon.running, validOpenIds]);
  useEffect(() => {
    try {
      localStorage.setItem(ACTIVE_VIEW_STORAGE_KEY, view);
    } catch {}
  }, [view]);
  useEffect(() => {
    if (!restoredSessionsReady || !snapshot.daemon.running) return;
    try {
      if (activeId) localStorage.setItem(ACTIVE_SESSION_STORAGE_KEY, activeId);
      else localStorage.removeItem(ACTIVE_SESSION_STORAGE_KEY);
    } catch {}
  }, [activeId, restoredSessionsReady, snapshot.daemon.running]);
  useEffect(() => {
    if (!restoredSessionsReady || !snapshot.daemon.running) return;
    if (
      activeId &&
      !sessionSnapshot.daemon.sessions.some((session) => session.id === activeId)
    )
      setActiveId(validOpenIds[0]);
    else if (!activeId && validOpenIds.length > 0)
      setActiveId(validOpenIds[0]);
  }, [
    sessionSnapshot.daemon.sessions,
    activeId,
    restoredSessionsReady,
    snapshot.daemon.running,
    validOpenIds,
  ]);
  useLayoutEffect(() => {
    const systemTheme = window.matchMedia("(prefers-color-scheme: dark)");
    const apply = (): void => {
      document.documentElement.dataset.theme = snapshot.settings.theme;
      document.documentElement.classList.toggle(
        "dark",
        snapshot.settings.theme === "dark" ||
          (snapshot.settings.theme === "system" && systemTheme.matches),
      );
    };
    apply();
    systemTheme.addEventListener("change", apply);
    return () => systemTheme.removeEventListener("change", apply);
  }, [snapshot.settings.theme]);

  useLayoutEffect(() => {
    const resolved = uiFontFamilyWithFallbacks(snapshot.settings.uiFontFamily, window.prospero.platform);
    if (resolved) document.documentElement.style.setProperty("--ui-font", resolved);
    else document.documentElement.style.removeProperty("--ui-font");
    return () => {
      document.documentElement.style.removeProperty("--ui-font");
    };
  }, [snapshot.settings.uiFontFamily]);
  useEffect(() => {
    if (snapshot.daemon.running && accountUsageKey) prefetchAccountUsage();
  }, [snapshot.daemon.running, accountUsageKey]);
  useEffect(() => {
    sidebarOpenRef.current = sidebarOpen;
  }, [sidebarOpen]);
  useEffect(() => {
    const adaptSidebar = (): void => {
      const preference = sidebarPreferenceRef.current;
      const next = window.innerWidth <= SIDEBAR_COLLAPSE_WIDTH
        ? false
        : window.innerWidth >= SIDEBAR_EXPAND_WIDTH
          ? preference ?? true
          : adaptiveSidebarOpen(window.innerWidth, sidebarOpenRef.current);
      if (next === sidebarOpenRef.current) return;
      sidebarOpenRef.current = next;
      setSidebarOpen(next);
    };
    window.addEventListener("resize", adaptSidebar);
    adaptSidebar();
    return () => window.removeEventListener("resize", adaptSidebar);
  }, []);
  const changeSidebarOpen = useCallback((open: boolean): void => {
    sidebarPreferenceRef.current = open;
    sidebarOpenRef.current = open;
    setSidebarOpen(open);
    try {
      localStorage.setItem(SIDEBAR_OPEN_STORAGE_KEY, String(open));
    } catch {}
  }, []);
  const openSession = useCallback((id: string, session?: SessionInfo, options: { openTab?: boolean } = {}): void => {
    setActiveRemoteId(undefined);
    setSelectedSwarmId(undefined);
    if (session && typeof session.id === "string" && session.id) {
      setHydratedSessions((current) =>
        upsertHydratedSession(current, session, HYDRATED_SESSION_CACHE_LIMIT),
      );
    }
    const targetSession = session ?? sessionSnapshot.daemon.sessions.find((item) => item.id === id);
    const workspace = targetSession ? (projectForSession(snapshotRef.current.projects, targetSession) ?? targetSession.cwd) : undefined;
    if (options.openTab !== false) {
      setShellMode("workspace");
      setOpenIds((current) => {
        const next = current.includes(id) ? current : [...current, id];
        persistWorkspaceTabs(workspace, next, id);
        return next;
      });
    }
    setActiveId(id);
    setView("workspaces");
    if (snapshotRef.current.unreadSessionIds.includes(id))
      void window.prospero.setSessionUnread(id, false);
  }, [persistWorkspaceTabs, sessionSnapshot.daemon.sessions]);
  const selectView = useCallback((next: View): void => {
    if (next !== "workspaces") setActiveRemoteId(undefined);
    void remote.refresh();
    setView(next);
  }, [remote.refresh]);
  const closeSession = (id: string): void => {
    const closingSession = sessionSnapshot.daemon.sessions.find((item) => item.id === id);
    const workspace = closingSession ? (projectForSession(snapshotRef.current.projects, closingSession) ?? closingSession.cwd) : undefined;
    const index = validOpenIds.indexOf(id);
    const next = validOpenIds.filter((item) => item !== id);
    setOpenIds(next);
    let nextActive = activeId;
    if (activeId === id) {
      const workspaceTabs = workspace
        ? validOpenIds.filter((item) => {
            const candidate = sessionSnapshot.daemon.sessions.find((s) => s.id === item);
            return candidate && (projectForSession(snapshotRef.current.projects, candidate) ?? candidate.cwd) === workspace;
          })
        : [];
      const wsIndex = workspaceTabs.indexOf(id);
      const remainingWsTabs = workspaceTabs.filter((item) => item !== id);
      nextActive = remainingWsTabs[Math.max(0, wsIndex - 1)] ?? next[Math.max(0, index - 1)];
      setActiveId(nextActive);
    }
    persistWorkspaceTabs(workspace, next, nextActive);
  };
  const forgetMissingSession = useCallback((id: string): void => {
    setHydratedSessions((current) => current.filter((session) => session.id !== id));
    setOpenIds((current) => current.filter((item) => item !== id));
    setActiveId((current) => current === id ? undefined : current);
    setEditingSession((current) => current === id ? undefined : current);
    void window.prospero.forgetMissingSession(id).catch(() => undefined);
  }, []);
  const [shellMode, setShellMode] = useState<ShellMode>(readStoredShellMode);
  useEffect(() => {
    try {
      localStorage.setItem(SHELL_MODE_STORAGE_KEY, shellMode);
    } catch {}
  }, [shellMode]);
  useEffect(() => {
    return window.prospero.browser.subscribeReveal((payload) => {
      if (payload?.urgent) {
        setShellMode("workspace");
        setView("workspaces");
        setActiveRemoteId(undefined);
      }
    });
  }, []);
  const [selectedBotId, setSelectedBotId] = useState<string>("master");
  const [selectedThreadsByBot, setSelectedThreadsByBot] = useState<Record<string, string>>({});
  const [selectedSwarmId, setSelectedSwarmId] = useState<string | undefined>(undefined);
  const [newSwarmOpen, setNewSwarmOpen] = useState(false);
  const [newSwarmWorkspace, setNewSwarmWorkspace] = useState<string | undefined>(undefined);
  const [botEditorState, setBotEditorState] = useState<{
    open: boolean;
    bot?: PublicBot | undefined;
    section?: BotEditorSection | undefined;
  }>({ open: false });
  const swarmsSupported =
    snapshot.daemon.running &&
    snapshot.daemon.capabilities?.includes("swarm.v1") === true &&
    typeof window.prospero?.swarmAction === "function";
  const botsSupported =
    snapshot.daemon.running &&
    snapshot.daemon.capabilities?.includes("bots.v1") === true &&
    typeof window.prospero?.botAction === "function";
  const botThreadSessionIdsRef = useRef<Set<string>>(new Set());
  const botSessionSignature = useMemo(
    () =>
      snapshot.daemon.sessions
        .filter((session) => botThreadSessionIdsRef.current.has(session.id))
        .map((session) => `${session.id}:${session.status}`)
        .slice(0, 60)
        .join("|"),
    [snapshot.daemon.sessions],
  );
  const [newSessionBotMode, setNewSessionBotMode] = useState(false);
  const [botCreating, setBotCreating] = useState(false);
  const botCreatingRef = useRef(false);
  const botSession = useMemo(() => {
    const structuredSessions = sessionSnapshot.daemon.sessions.filter(
      (session) => session.kind === "structured",
    );
    if (botSessionId) {
      const exact = structuredSessions.find((session) => session.id === botSessionId);
      if (exact) return exact;
    }
    return structuredSessions.find((session) => isProsperoBotSession(session) && !session.archived)
      ?? structuredSessions.find((session) => isProsperoBotSession(session));
  }, [botSessionId, sessionSnapshot.daemon.sessions]);
  useEffect(() => {
    if (!botSession) return;
    if (botSession.id !== botSessionId) {
      setBotSessionId(botSession.id);
      try {
        localStorage.setItem(PROSPERO_BOT_SESSION_STORAGE_KEY, botSession.id);
      } catch {}
    }
    setOpenIds((current) =>
      current.includes(botSession.id) ? current.filter((id) => id !== botSession.id) : current,
    );
  }, [botSession, botSessionId]);
  const switchBotSession = useCallback((nextSession: SessionInfo): void => {
    setBotSessionId(nextSession.id);
    try {
      localStorage.setItem(PROSPERO_BOT_SESSION_STORAGE_KEY, nextSession.id);
    } catch {}
    openSession(nextSession.id, nextSession, { openTab: false });
  }, [openSession]);
  const openNewSession = useCallback((project?: string): void => {
    if (!project && view === "workspaces" && activeRemote) { setRemoteSessionRequest(request => request + 1); return; }
    setNewSessionBotMode(false);
    setInitialSessionDraft(undefined);
    setNewSessionProject(sessionLaunchProject(sessionSnapshot, project, activeRemoteId ? undefined : activeId));
    setNewSessionSource(undefined);
    setCreateTab("session"); setNewSessionOpen(true);
  }, [activeId, activeRemote, activeRemoteId, sessionSnapshot, view]);
  const configureBotSession = useCallback((): void => {
    setNewSessionBotMode(true);
    setInitialSessionDraft(undefined);
    setNewSessionProject(sessionLaunchProject(sessionSnapshot, undefined, activeRemoteId ? undefined : activeId));
    setNewSessionSource(undefined);
    setCreateTab("session");
    setNewSessionOpen(true);
  }, [activeId, activeRemoteId, sessionSnapshot]);
  const botsState = useBots(botsSupported, botSessionSignature);
  const swarmsState = useSwarms(swarmsSupported, { active: shellMode === "workspace" && view === "workspaces" });
  const activeSwarmId = useMemo(
    () =>
      selectedSwarmId && swarmsState.swarms.some((item) => item.id === selectedSwarmId)
        ? selectedSwarmId
        : undefined,
    [selectedSwarmId, swarmsState.swarms],
  );
  const selectSwarm = useCallback((swarmId: string): void => {
    setSelectedSwarmId(swarmId);
    setShellMode("workspace");
    setView("workspaces");
    setActiveRemoteId(undefined);
  }, []);
  const openNewSwarm = useCallback((workspace?: string): void => {
    setShellMode("workspace");
    setView("workspaces");
    setActiveRemoteId(undefined);
    setNewSwarmWorkspace(workspace);
    setNewSwarmOpen(true);
  }, []);
  useEffect(() => {
    botThreadSessionIdsRef.current = new Set(
      botsState.bots.flatMap((bot) => bot.threads.map((thread) => thread.sessionId)),
    );
  }, [botsState.bots]);
  const seenBotNoticeIdsRef = useRef<Set<string>>(new Set());
  const botNoticesInitializedRef = useRef(false);
  useEffect(() => {
    if (!botsState.bots.length) return;
    if (!botNoticesInitializedRef.current) {
      botNoticesInitializedRef.current = true;
      for (const b of botsState.bots) {
        if (b.latestProactiveNotice) seenBotNoticeIdsRef.current.add(b.latestProactiveNotice.id);
      }
      return;
    }
    for (const b of botsState.bots) {
      const notice = b.latestProactiveNotice;
      if (!notice || notice.read || seenBotNoticeIdsRef.current.has(notice.id)) continue;
      seenBotNoticeIdsRef.current.add(notice.id);
      notify({
        kind: "warning",
        title: `${b.avatar} ${b.name} · ${notice.title}`,
        message: notice.summary,
        key: `bot-notice:${notice.id}`,
      });
      if (typeof document !== "undefined" && document.hidden && typeof Notification !== "undefined" && Notification.permission === "granted") {
        try {
          new Notification(`${b.avatar} ${b.name} · ${notice.title}`, { body: notice.summary });
        } catch {}
      }
    }
  }, [botsState.bots]);
  const selectedBot = useMemo(
    () =>
      botsState.bots.find((item) => item.id === selectedBotId) ??
      botsState.bots.find((item) => item.kind === "master") ??
      botsState.bots[0],
    [botsState.bots, selectedBotId],
  );
  const activeBotThread = useMemo(() => {
    if (!selectedBot) return undefined;
    const preferredId = selectedThreadsByBot[selectedBot.id];
    return (
      selectedBot.threads.find((thread) => thread.id === preferredId) ??
      selectedBot.threads.find((thread) => thread.isPrimary) ??
      selectedBot.threads[0]
    );
  }, [selectedBot, selectedThreadsByBot]);
  const handleShellModeChange = useCallback((mode: ShellMode): void => {
    setShellMode(mode);
    if (mode === "bots") setSelectedSwarmId(undefined);
    setView("workspaces");
    setActiveRemoteId(undefined);
  }, []);
  const selectBot = useCallback((botId: string): void => {
    setSelectedBotId(botId);
    setSelectedSwarmId(undefined);
    setShellMode("bots");
    setView("workspaces");
    setActiveRemoteId(undefined);
  }, []);
  const selectBotThread = useCallback((botId: string, threadId: string): void => {
    setSelectedBotId(botId);
    setSelectedSwarmId(undefined);
    setSelectedThreadsByBot((current) => ({ ...current, [botId]: threadId }));
    setShellMode("bots");
    setView("workspaces");
    setActiveRemoteId(undefined);
  }, []);
  const createBotThread = useCallback((explicitBotId?: string): void => {
    const targetBotId = explicitBotId ?? selectedBot?.id ?? "master";
    void runBotAction({ kind: "thread.create", botId: targetBotId, title: null })
      .then((result) => {
        if (result.bots) botsState.applyBots(result.bots);
        if (result.thread) {
          selectBotThread(targetBotId, result.thread.id);
        } else {
          selectBot(targetBotId);
        }
      })
      .catch((reason) => setSessionActionError(reportError(reason)));
  }, [botsState.applyBots, selectBot, selectBotThread, selectedBot?.id]);
  const archiveBotThread = useCallback((botId: string, threadId: string): void => {
    setSelectedThreadsByBot((current) => {
      if (current[botId] !== threadId) return current;
      const next = { ...current };
      delete next[botId];
      return next;
    });
    void runBotAction({ kind: "thread.archive", botId, threadId })
      .then((result) => {
        if (result.bots) botsState.applyBots(result.bots);
      })
      .catch((reason) => setSessionActionError(reportError(reason)));
  }, [botsState.applyBots]);
  const openBotSession = useCallback((): void => {
    if (botsSupported) {
      selectBot("master");
      return;
    }
    if (botSession) {
      if (botSession.archived || snapshotRef.current.archivedSessionIds.includes(botSession.id)) {
        void window.prospero.setSessionArchived(botSession.id, false).catch(() => undefined);
      }
      openSession(botSession.id, botSession, { openTab: false });
      return;
    }
    if (botCreatingRef.current) return;
    const cwd =
      snapshotRef.current.projects[0] ||
      sessionSnapshot.daemon.sessions[0]?.cwd;
    if (!cwd) {
      setSessionActionError(
        t("请先添加一个项目工作区再创建会话", "Add a project workspace before starting a session"),
      );
      return;
    }
    botCreatingRef.current = true;
    setBotCreating(true);
    const codexAccounts = sessionLaunchAccounts(snapshotRef.current.accounts, "codex");
    const accountId = defaultSessionLaunchAccountId(codexAccounts, "codex");
    void (async () => {
      try {
        const created = await window.prospero.createSession({
          cwd,
          agent: "codex",
          kind: "structured",
          model: "gpt-6-astra",
          approvalPolicy: "yolo",
          ...(accountId ? { accountId } : {}),
        });
        const named: SessionInfo = {
          ...created,
          title: PROSPERO_BOT_TITLE,
          displayTitle: PROSPERO_BOT_TITLE,
          model: created.model ?? "gpt-6-astra",
        };
        await window.prospero.renameSession(created.id, PROSPERO_BOT_TITLE).catch(() => undefined);
        setBotSessionId(created.id);
        try {
          localStorage.setItem(PROSPERO_BOT_SESSION_STORAGE_KEY, created.id);
        } catch {}
        openSession(created.id, named, { openTab: false });
      } catch (reason) {
        setSessionActionError(reportError(reason));
      } finally {
        botCreatingRef.current = false;
        setBotCreating(false);
      }
    })();
  }, [botSession, openSession, sessionSnapshot.daemon.sessions, t]);
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent): void => {
      if (matchesDesktopShortcut(event, "k", window.prospero.platform)) {
        event.preventDefault();
        setLauncher("command");
      } else if (matchesDesktopShortcut(event, "p", window.prospero.platform)) {
        event.preventDefault();
        setLauncher("quick");
      } else if (matchesDesktopShortcut(event, "n", window.prospero.platform)) {
        event.preventDefault();
        if (!event.repeat) {
          if (shellMode === "bots") createBotThread();
          else openNewSession();
        }
      }
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [createBotThread, openNewSession, shellMode]);
  const [archiveBinding, setArchiveBinding] = useState<{ session: SessionInfo; archived: boolean }>();
  const toggleArchive = useCallback((id: string, passedSession?: SessionInfo): void => {
    const session = passedSession ?? snapshotRef.current.daemon.sessions.find(item => item.id === id);
    const currentlyArchived = Boolean(session?.archived) || snapshotRef.current.archivedSessionIds.includes(id);
    const archived = !currentlyArchived;
    if (session && archived && needsNativeBinding(session) && !isSessionEndedStatus(session.status)) { setArchiveBinding({ session, archived }); return; }
    void window.prospero.setSessionArchived(id, archived).then((nextSnapshot) => {
      if (archived) {
        setOpenIds(current => current.filter(item => item !== id));
        setActiveId(current => current === id ? undefined : current);
      } else {
        const resumed = nextSnapshot.daemon.sessions.find(item => item.id === id) ?? (session ? { ...session, archived: false } : undefined);
        if (resumed) {
          setHydratedSessions(current => [...current.filter(item => item.id !== id), resumed]);
        }
        setOpenIds(current => current.includes(id) ? current : [...current, id]);
        setActiveId(id);
      }
    }).catch(reason => isMissingSessionError(reason) ? forgetMissingSession(id) : setSessionActionError(reportError(reason)));
  }, [forgetMissingSession]);
  const togglePin = useCallback((id: string): void => {
    void window.prospero
      .setSessionPinned(id, !snapshotRef.current.pinnedSessionIds.includes(id))
      .catch((reason) => isMissingSessionError(reason) ? forgetMissingSession(id) : setSessionActionError(reportError(reason)));
  }, [forgetMissingSession]);
  const setUnread = useCallback((id: string, unread: boolean): void => {
    void window.prospero
      .setSessionUnread(id, unread)
      .catch((reason) => isMissingSessionError(reason) ? forgetMissingSession(id) : setSessionActionError(reportError(reason)));
  }, [forgetMissingSession]);
  const activeIdRef = useRef(activeId);
  activeIdRef.current = activeId;
  const activateWorkspaceTab = useCallback((id: string): void => {
    openSession(id, undefined, { openTab: true });
  }, [openSession]);
  const activateWorkspaceSession = useCallback((id: string): void => {
    openSession(id);
  }, [openSession]);
  const toggleWorkspaceFocus = useCallback((): void => {
    setFocus((current) => !current);
  }, []);
  const reorderWorkspaceTabs = useCallback((ids: string[]): void => {
    setOpenIds((current) => {
      const next = [...ids, ...current.filter((id) => !ids.includes(id))];
      const first = snapshotRef.current.daemon.sessions.find((item) => item.id === ids[0]);
      persistWorkspaceTabs(first ? (projectForSession(snapshotRef.current.projects, first) ?? first.cwd) : undefined, next, activeIdRef.current);
      return next;
    });
  }, [persistWorkspaceTabs]);
  const [focus, setFocus] = useState(() => {
    try {
      return localStorage.getItem(FOCUS_STORAGE_KEY) === "true";
    } catch {
      return false;
    }
  });
  useEffect(() => {
    try {
      localStorage.setItem(FOCUS_STORAGE_KEY, String(focus));
    } catch {}
  }, [focus]);
  useEffect(() => {
    const onKey = (event: KeyboardEvent): void => {
      if (view !== "workspaces" || !matchesFocusShortcut(event, window.prospero.platform)) return;
      event.preventDefault();
      event.stopPropagation();
      setFocus((current) => !current);
    };
    window.addEventListener("keydown", onKey, true);
    return () => window.removeEventListener("keydown", onKey, true);
  }, [view]);
  const branching = useRef(new Set<string>());
  const forkSession = useCallback((session: SessionInfo): void => {
    if (branching.current.has(session.id)) return;
    if (!snapshotRef.current.daemon.capabilities?.includes(session.kind === "pty" ? "session.terminal-fork-picker.v1" : session.agent === "claude" ? "session.claude-fork.v1" : "session.codex-fork.v1")) {
      setSessionActionError(t("请更新 Rust daemon 后使用聊天分支。", "Update the Rust daemon to branch chats.")); return;
    }
    branching.current.add(session.id);
    setSessionActionError(undefined);
    void window.prospero.forkSession(session.id).then(async created => {
      openSession(created.id, created, { openTab: true });
      try {
        await window.prospero.renameSession(created.id, t(`${sessionLabel(session)} · 分支`, `${sessionLabel(session)} · Branch`));
      } catch (reason) {
        setSessionActionError(t(`分支已创建，但名称保存失败：${reportError(reason)}`, `The branch was created, but its name could not be saved: ${reportError(reason)}`));
      }
    }).catch(reason => setSessionActionError(reportError(reason)))
      .finally(() => branching.current.delete(session.id));
  }, [openSession, t]);
  const duplicateSession = useCallback((session: SessionInfo): void => {
    setSessionActionError(undefined);
    void (async () => {
      const supportedAgents: SessionCreateInput["agent"][] = [
        "codex",
        "claude",
        "agy",
        "deepseek",
        "opencode",
        "pi",
        "grok",
        "trae",
        "shell",
      ];
      const agent = supportedAgents.includes(
        session.agent as SessionCreateInput["agent"],
      )
        ? (session.agent as SessionCreateInput["agent"])
        : "shell";
      const project = session.cwd;
      if (!project) return;
      const approvalPolicy =
        session.approvalPolicy === "strict" || session.approvalPolicy === "yolo"
          ? session.approvalPolicy
          : "standard";
      const kind =
        session.kind === "structured" &&
        ["codex", "claude", "agy", "deepseek", "opencode", "pi"].includes(agent)
          ? "structured"
          : "pty";
      const accountState = duplicateSessionAccountState(snapshotRef.current.accounts, session);
      if (accountState === "missing") {
        throw new Error(t(
          `原会话账号“${session.accountName ?? session.accountId}”已删除，无法安全复制`,
          `The source account “${session.accountName ?? session.accountId}” was deleted and cannot be copied safely`,
        ));
      }
      if (accountState === "unavailable") {
        throw new Error(t(
          `原会话账号“${session.accountName ?? session.accountId}”当前不可用`,
          `The source account “${session.accountName ?? session.accountId}” is unavailable`,
        ));
      }
      const created = await window.prospero.createSession({
        cwd: project,
        sourceSessionId: session.id,
        agent,
        kind,
        approvalPolicy,
        ...(session.accountId ? { accountId: session.accountId } : {}),
        ...(session.model ?? session.agentControls?.currentModel ? { model: session.model ?? session.agentControls?.currentModel } : {}),
        ...(session.effort ?? session.agentControls?.currentEffort ? { effort: session.effort ?? session.agentControls?.currentEffort } : {}),
        ...(session.agentControls?.currentMode === "plan" ? { mode: "plan" as const } : {}),
      });
      openSession(created.id, created, { openTab: true });
      try {
        await window.prospero.renameSession(
          created.id,
          t(`${sessionLabel(session)} 副本`, `${sessionLabel(session)} Copy`),
        );
      } catch (reason) {
        setSessionActionError(t(
          `副本已打开，但名称保存失败：${reportError(reason)}`,
          `The copy opened, but its name could not be saved: ${reportError(reason)}`,
        ));
      }
    })().catch((reason) => setSessionActionError(t(
      `无法复制会话：${reportError(reason)}`,
      `Unable to duplicate the session: ${reportError(reason)}`,
    )));
  }, [openSession, t]);
  const navigation = useNavigationHistory({ view, activeId: view === "workspaces" && !activeRemoteId ? activeId : undefined, activeRemoteId }, (destination) => {
    setView(destination.view); setActiveRemoteId(destination.activeRemoteId);
    if (destination.view === "workspaces") setActiveId(destination.activeId);
    if (destination.activeId) { setActiveId(destination.activeId); }
  });
  useEffect(() => {
    const navigate = (event: KeyboardEvent): void => { if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return; if (event.key === "ArrowLeft" && navigation.canBack) { event.preventDefault(); navigation.back(); } if (event.key === "ArrowRight" && navigation.canForward) { event.preventDefault(); navigation.forward(); } };
    window.addEventListener("keydown", navigate);
    return () => window.removeEventListener("keydown", navigate);
  }, [navigation]);
  const exitFocus = useCallback(() => setFocus(false), []);
  const retryRemote = useCallback(() => { void remote.refresh(); }, [remote.refresh]);
  const workspaceFocus = focus && view === "workspaces";
  const localWorkspaceVisible = shellMode === "workspace" && view === "workspaces" && !activeRemote && !(activeRemoteId && !remote.ready);
  const [localWorkspaceVisited, setLocalWorkspaceVisited] = useState(false);
  if (localWorkspaceVisible && !localWorkspaceVisited) setLocalWorkspaceVisited(true);
  const [topbarActionsContainer] = useState<HTMLDivElement | null>(() => {
    if (typeof document === "undefined") return null;
    const element = document.createElement("div");
    element.className = "workspace-topbar-actions-host";
    return element;
  });
  return (
    <TooltipProvider>
    <ProjectToolsProvider>
    <SidebarProvider
      open={sidebarOpen}
      onOpenChange={changeSidebarOpen}
      className="prospero-shell"
    >
      <WindowsTitlebar canBack={navigation.canBack} canForward={navigation.canForward} onBack={navigation.back} onForward={navigation.forward} onAction={(action) => { if (action === "new-session") { if (shellMode === "bots") createBotThread(); else openNewSession(); } if (action === "settings") selectView("settings"); if (action === "command") setLauncher("command"); }} />
      <a className="skip-link" href="#main-content">
        {t("跳到主内容", "Skip to main content")}
      </a>
      <SidebarTrigger className="sidebar-drawer-trigger" aria-label={t("打开侧边栏", "Open sidebar")} />
      <ShellSidebar
        snapshot={sessionSnapshot}
        view={view}
        shellMode={shellMode}
        onShellModeChange={handleShellModeChange}
        swarms={swarmsState.swarms}
        selectedSwarmId={activeSwarmId}
        onSelectSwarm={selectSwarm}
        onOpenNewSwarm={openNewSwarm}
        bots={botsState.bots}
        selectedBotId={selectedBot?.id}
        onSelectBot={selectBot}
        onNewBotThread={createBotThread}
        onOpenNewBot={() => setBotEditorState({ open: true })}
        onEditBot={(targetBot) => setBotEditorState({ open: true, bot: targetBot })}
        activeId={activeRemoteId || activeSwarmId ? undefined : activeId}
        botSession={botSession}
        botBusy={botCreating}
        onOpenBotSession={openBotSession}
        onConfigureBotSession={configureBotSession}
        onView={selectView}
        onOpenSession={openSession}
        onNewSession={openNewSession}
        onTogglePin={togglePin}
        onToggleArchive={toggleArchive}
        onRenameProject={setEditingProject}
        onRenameSession={setEditingSession}
        onDuplicateSession={duplicateSession}
        onForkSession={forkSession}
        onSetUnread={setUnread}
        onAddWorkspace={openAddWorkspace}
        remoteWorkspaces={remote.workspaces}
        activeRemoteId={view === "workspaces" ? activeRemoteId : undefined}
        onOpenRemote={openRemoteWorkspace}
        onUpdateRemote={remote.upsert}
        onForgetRemote={remote.forget}
        focus={workspaceFocus}
        onExitFocus={exitFocus}
        remoteError={remote.error}
        remoteLoading={remote.loading}
        onRetryRemote={retryRemote}
      />
      <SidebarInset id="main-content" tabIndex={-1} className="prospero-main">

        <div className={cn("main-viewport", shellMode === "workspace" && pendingSessionDraft && (view === "providers" || view === "workspaces") && "has-session-draft")} style={{ position: "relative" }}>
          {shellMode === "workspace" && pendingSessionDraft && (view === "providers" || view === "workspaces") && <div className="session-draft-banner" role="region" aria-label={t("待继续的新建会话", "Pending session draft")}>
            <div><strong>{t("配置完成后继续创建会话", "Continue creating your session after setup")}</strong><p title={pendingSessionDraft.input.cwd}>{pendingSessionDraft.input.cwd}</p></div>
            <Button size="sm" onClick={() => {
              setInitialSessionDraft(pendingSessionDraft);
              setNewSessionProject(pendingSessionDraft.input.cwd);
              setNewSessionSource(undefined);
              setCreateTab("session");
              setPendingSessionDraft(undefined);
              setNewSessionOpen(true);
            }}>{t("继续创建", "Continue creation")}</Button>
            <Button variant="ghost" size="sm" onClick={() => setPendingSessionDraft(undefined)}>{t("放弃草稿", "Discard draft")}</Button>
          </div>}
          {sessionActionError && <Alert variant="destructive" className="session-action-error"><CircleAlert /><AlertTitle>{t("会话操作失败", "Session action failed")}</AlertTitle><AlertDescription>{sessionActionError}</AlertDescription><Button variant="ghost" size="sm" className="ml-auto" onClick={() => setSessionActionError(undefined)}>{t("关闭", "Dismiss")}</Button></Alert>}
          <Suspense
            fallback={
              <div className="boot-screen">
                <Spinner />
                <span>{shellMode === "bots" ? t("正在加载…", "Loading…") : "Loading workspace…"}</span>
              </div>
            }
          >
            {view === "remote" ? (
              <RemoteHostsPane settings={sessionSnapshot.settings} />
            ) : view === "mobile" ? (
              <DevicesPane snapshot={sessionSnapshot} />
            ) : view === "workspaces" ? (
              shellMode === "bots" ? (
                <BotsModePane
                  bot={selectedBot}
                  activeThread={activeBotThread}
                  snapshot={sessionSnapshot}
                  onSelectThread={selectBotThread}
                  onArchiveThread={archiveBotThread}
                  onEditBot={(targetBot, section) => setBotEditorState({ open: true, bot: targetBot, section })}
                  onOpenNewBot={() => setBotEditorState({ open: true })}
                  onBotsUpdated={botsState.applyBots}
                />
              ) : activeRemote ? <RemoteWorkspacePane key={activeRemote.id} workspace={activeRemote} settings={sessionSnapshot.settings} focus={focus} onToggleFocus={() => setFocus(current => !current)} newSessionRequest={remoteSessionRequest} /> : activeRemoteId && !remote.ready ? <div className="boot-screen"><p role={remote.error ? "alert" : "status"}>{remote.error ?? t("正在恢复远程工作区…", "Restoring remote workspace…")}</p>{remote.error && <Button onClick={() => void remote.refresh()}>{t("重试", "Retry")}</Button>}</div> : null
            ) : view === "providers" ? (
              <AccountsPane snapshot={sessionSnapshot} onOpenSession={openSession} onUseModelSource={selection => { setInitialSessionDraft(undefined); setNewSessionProject(undefined); setNewSessionSource(selection); setCreateTab("session"); setNewSessionOpen(true); }} />
            ) : view === "skills" ? (
              <SkillsPane snapshot={sessionSnapshot} />
            ) : view === "diagnostics" ? (
              <LogsPane snapshot={sessionSnapshot} />
            ) : (
              <SettingsPane snapshot={sessionSnapshot} />
            )}
          </Suspense>
          {(localWorkspaceVisited || localWorkspaceVisible) && <Suspense fallback={localWorkspaceVisible ? (
            <div className="boot-screen" role="status" aria-live="polite">
              <Spinner />
              <span>{t("正在加载工作区…", "Loading workspace…")}</span>
            </div>
          ) : null}><div className="local-workspace-container" inert={!localWorkspaceVisible} aria-hidden={!localWorkspaceVisible} style={{ position: "absolute", inset: 0, visibility: localWorkspaceVisible ? "visible" : "hidden" }}>
              {!workspaceFocus && (validOpenIds.length > 0 || Boolean(botSession) || localWorkspaceVisible) && <WorkspaceTabs snapshot={sessionSnapshot} openIds={openIds} activeId={activeId} botSession={botSession} botBusy={botCreating} actionsContainer={topbarActionsContainer} swarms={swarmsSupported ? swarmsState.swarms : undefined} activeSwarmId={activeSwarmId} onSelectBot={openBotSession} onSelectSwarm={selectSwarm} onCloseSwarm={(id) => { if (activeSwarmId === id) setSelectedSwarmId(undefined); }} onActivate={activateWorkspaceTab} onClose={closeSession} onTogglePin={togglePin} onReorder={reorderWorkspaceTabs} onNewSession={openNewSession} />}
              {activeSwarmId && (
                <div id="workspace-swarm-panel" role="tabpanel" className="workspace-swarm-host">
                  <Suspense fallback={
                    <div className="boot-screen" role="status" aria-live="polite">
                      <Spinner />
                      <span>{t("正在加载 Swarm…", "Loading Swarm…")}</span>
                    </div>
                  }>
                    <SwarmModePane
                      swarmId={activeSwarmId}
                      swarms={swarmsState.swarms}
                      snapshot={sessionSnapshot}
                      supported={swarmsSupported}
                      onSelectSwarm={setSelectedSwarmId}
                      onOpenNewSwarm={() => openNewSwarm()}
                      onSwarmsUpdated={swarmsState.applySwarms}
                      onOpenFullSession={(sessionId, session) => openSession(sessionId, session, { openTab: true })}
                      onBackToSessions={() => setSelectedSwarmId(undefined)}
                    />
                  </Suspense>
                </div>
              )}
              <div className="workspace-pane-host" style={activeSwarmId ? { display: "none" } : undefined}>
                <WorkspacePane
                  active={localWorkspaceVisible && !activeSwarmId}
                  focus={focus}
                  snapshot={sessionSnapshot}
                  activeId={activeId}
                  openIds={validOpenIds}
                  topbarActionsHost={topbarActionsContainer}
                  onActivate={activateWorkspaceSession}
                  onClose={closeSession}
                  onNewSession={openNewSession}
                  onTogglePin={togglePin}
                  onToggleFocus={toggleWorkspaceFocus}
                  onAddWorkspace={openAddWorkspace}
                  onMissingSession={forgetMissingSession}
                  onFocusedSessionChange={setFocusedSessionId}
                  onSwitchBotSession={switchBotSession}
                  onOpenSwarm={selectSwarm}
                  onOpenNewSwarm={swarmsSupported ? openNewSwarm : undefined}
                />
              </div></div></Suspense>}
        </div>
      </SidebarInset>
      {archiveBinding && <Suspense fallback={null}><NativeSessionBindingDialog session={archiveBinding.session} archived={archiveBinding.archived} onClose={() => setArchiveBinding(undefined)} onDone={() => {
        if (archiveBinding.archived) { setOpenIds(current => current.filter(id => id !== archiveBinding.session.id)); setActiveId(current => current === archiveBinding.session.id ? undefined : current); }
        setArchiveBinding(undefined);
      }} /></Suspense>}
      {newSessionOpen && (
        <NewSessionDialog
          snapshot={sessionSnapshot}
          project={newSessionProject}
          open
          onOpenChange={(next) => {
            setNewSessionOpen(next);
            if (!next) setNewSessionBotMode(false);
          }}
          onCreated={(session) => {
            if (newSessionBotMode) {
              setNewSessionBotMode(false);
              switchBotSession(session);
              return;
            }
            setNewSessionBotMode(false);
            openSession(session.id, session, { openTab: true });
          }}
          remoteWorkspaces={remote.workspaces}
          onRemoteWorkspace={openRemoteWorkspace}
          onManageHosts={() => selectView("remote")}
          initialTab={createTab}
          initialDraft={initialSessionDraft}
          onConfigureAccounts={(draft) => {
            setPendingSessionDraft(draft);
            setNewSessionOpen(false);
            selectView("providers");
          }}
          onSwitchToSwarm={(workspace) => openNewSwarm(workspace)}
          initialSource={newSessionSource}
          botMode={newSessionBotMode}
        />
      )}
      {editingProject && (
        <ProjectRenameDialog
          project={editingProject}
          currentName={
            snapshot.projectAliases[editingProject.toLocaleLowerCase()] ||
            editingProject.split(/[\\/]/).filter(Boolean).at(-1) ||
            editingProject
          }
          open
          onOpenChange={(open) => {
            if (!open) setEditingProject(undefined);
          }}
        />
      )}
      {editingSession && (
        <SessionRenameDialog
          session={sessionSnapshot.daemon.sessions.find(
            (session) => session.id === editingSession,
          )}
          open
          onOpenChange={(open) => {
            if (!open) setEditingSession(undefined);
          }}
        />
      )}
      {botEditorState.open && (
        <Suspense fallback={null}>
          <BotEditorDialog
            open
            bot={botEditorState.bot}
            liveBot={
              botEditorState.bot
                ? (botsState.bots.find((b) => b.id === botEditorState.bot?.id) ?? botEditorState.bot)
                : undefined
            }
            initialSection={botEditorState.section ?? "persona"}
            snapshot={sessionSnapshot}
            onOpenChange={(next) => {
              if (!next) setBotEditorState({ open: false });
            }}
            onSaved={(savedBot, nextBots) => {
              botsState.applyBots(nextBots);
              selectBot(savedBot.id);
            }}
            onDeleted={(nextBots) => {
              botsState.applyBots(nextBots);
              selectBot("master");
            }}
          />
        </Suspense>
      )}
      {newSwarmOpen && (
        <Suspense fallback={null}>
          <NewSwarmDialog
            open
            snapshot={sessionSnapshot}
            initialWorkspace={newSwarmWorkspace}
            onOpenChange={(next) => {
              setNewSwarmOpen(next);
              if (!next) setNewSwarmWorkspace(undefined);
            }}
            onCreateSwarm={async (input) => {
              const res = await runSwarmAction(input);
              if (res.swarms) {
                swarmsState.applySwarms(res.swarms);
              } else if (res.swarm?.swarm) {
                swarmsState.applySwarms([
                  res.swarm.swarm,
                  ...swarmsState.swarms.filter((item) => item.id !== res.swarm!.swarm.id),
                ]);
              } else {
                void swarmsState.refresh();
              }
              if (res.swarm?.swarm.id) {
                selectSwarm(res.swarm.swarm.id);
              }
            }}
          />
        </Suspense>
      )}
      {launcher && (
        <CommandDialog
          open
          onOpenChange={(open) => {
            if (!open) setLauncher(undefined);
          }}
          mode={launcher}
          snapshot={sessionSnapshot}
          onView={selectView}
          onOpenSession={openSession}
          onNewSession={openNewSession}
          onNewSwarm={() => openNewSwarm()}
        />
      )}
    </SidebarProvider>
    </ProjectToolsProvider>
    </TooltipProvider>
  );
}
