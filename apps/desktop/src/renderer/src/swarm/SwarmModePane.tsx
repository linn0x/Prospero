import { useEffect, useMemo, useState } from "react";
import {
  AlertTriangle,
  Archive,
  ArrowLeft,
  Boxes,
  FolderKanban,
  LayoutGrid,
  MessageSquare,
  PanelRight,
  Pencil,
  Plus,
  Trash2,
  X,
} from "lucide-react";
import type {
  DesktopSnapshot,
  SessionInfo,
  SwarmActionResult,
  SwarmSummary,
} from "../../../shared/types";
import { Alert, AlertAction, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Spinner } from "@/components/ui/spinner";
import { useLocale } from "../locale";
import { displayError } from "../state";
import { AddWorkerDialog } from "./AddWorkerDialog";
import { SwarmBoard } from "./SwarmBoard";
import { SwarmMemberInspector } from "./SwarmMemberInspector";
import { SwarmOverview } from "./SwarmOverview";
import { SwarmRoster } from "./SwarmRoster";
import { runSwarmAction, useSwarmDetail } from "./use-swarms";
import "./swarm.css";

export type SwarmCenterTab = "overview" | "board";

function pathBasename(value: string): string {
  return value.split(/[\\/]/).filter(Boolean).at(-1) || value;
}

/** Dismissible warning banner for non-fatal Swarm action notices (e.g. preserved dirty worktree on kill). */
export function SwarmWarningBanner({
  warning,
  onDismiss,
}: {
  warning: string;
  onDismiss: () => void;
}) {
  const { t } = useLocale();
  return (
    <Alert
      data-testid="swarm-warning-banner"
      className="mx-3 mt-2 border-warning/40 bg-warning-soft text-foreground"
    >
      <AlertTriangle className="text-warning" />
      <AlertTitle>{t("操作提醒", "Warning")}</AlertTitle>
      <AlertDescription>{warning}</AlertDescription>
      <AlertAction>
        <Button
          variant="ghost"
          size="icon-xs"
          aria-label={t("关闭提醒", "Dismiss warning")}
          onClick={onDismiss}
        >
          <X className="size-3.5" />
        </Button>
      </AlertAction>
    </Alert>
  );
}

/** First-class 3-pane Swarm Workbench: Roster (left), Overview/Board (center), Member Inspector (right). */
export function SwarmModePane({
  swarmId,
  swarms,
  snapshot,
  supported,
  onSelectSwarm,
  onOpenNewSwarm,
  onSwarmsUpdated,
  onOpenFullSession,
  onBackToSessions,
}: {
  swarmId: string | undefined;
  swarms: SwarmSummary[];
  snapshot: DesktopSnapshot;
  supported: boolean;
  onSelectSwarm: (swarmId: string | undefined) => void;
  onOpenNewSwarm: () => void;
  onSwarmsUpdated: (swarms: SwarmSummary[]) => void;
  onOpenFullSession?: (sessionId: string, session?: SessionInfo) => void;
  onBackToSessions?: () => void;
}) {
  const { t } = useLocale();
  const [centerTab, setCenterTab] = useState<SwarmCenterTab>("overview");
  const [selectedChannel, setSelectedChannel] = useState<string>("all");
  const [selectedMemberName, setSelectedMemberName] = useState<string | undefined>(
    "coordinator",
  );
  const [inspectorOpen, setInspectorOpen] = useState(true);
  const [addWorkerOpen, setAddWorkerOpen] = useState(false);
  const [editingTitle, setEditingTitle] = useState(false);
  const [titleDraft, setTitleDraft] = useState("");
  const [deleteDialogOpen, setDeleteDialogOpen] = useState(false);
  const [actionBusy, setActionBusy] = useState(false);
  const [actionError, setActionError] = useState<string | undefined>(undefined);
  const [actionWarning, setActionWarning] = useState<string | undefined>(undefined);

  const sessionSignature = useMemo(
    () =>
      snapshot.daemon.sessions
        .map((s) => `${s.id}:${s.status}:${s.pendingPermissions ?? 0}:${s.pendingQuestions ?? 0}`)
        .slice(0, 60)
        .join("|"),
    [snapshot.daemon.sessions],
  );

  const detailState = useSwarmDetail(swarmId, supported, {
    active: Boolean(swarmId),
    sessionSignature,
  });

  const summary = useMemo(
    () => detailState.swarm ?? swarms.find((s) => s.id === swarmId),
    [detailState.swarm, swarmId, swarms],
  );

  const detail = detailState.detail;

  useEffect(() => {
    setSelectedChannel("all");
    setEditingTitle(false);
    setActionError(undefined);
    setActionWarning(undefined);
    setSelectedMemberName("coordinator");
  }, [swarmId]);

  useEffect(() => {
    if (!detail) return;
    if (
      selectedMemberName &&
      !detail.members.some((m) => m.name === selectedMemberName)
    ) {
      setSelectedMemberName(
        detail.members.find((m) => m.role === "coordinator")?.name ??
          detail.members[0]?.name,
      );
    }
  }, [detail, selectedMemberName]);

  const selectedMember = useMemo(
    () => detail?.members.find((m) => m.name === selectedMemberName),
    [detail?.members, selectedMemberName],
  );

  const applyActionResult = (res: Pick<SwarmActionResult, "swarm" | "swarms" | "warning">) => {
    if (res.swarm) detailState.applyDetail(res.swarm, false);
    if (res.swarms) onSwarmsUpdated(res.swarms);
    const nextWarning = res.warning?.trim();
    if (nextWarning) setActionWarning(nextWarning);
  };

  if (!swarmId || !summary) {
    return (
      <div className="swarm-pane" data-testid="swarm-empty-pane">
        <div className="swarm-empty-hero">
          <div className="swarm-empty-hero-icon">
            <Boxes className="size-7" />
          </div>
          <h2 className="m-0 text-lg font-semibold">
            {t("欢迎来到 Prospero Swarm 模式", "Welcome to Prospero Swarm Mode")}
          </h2>
          <p className="m-0 text-sm text-muted-foreground">
            {t(
              "在 Swarm 模式中，Coordinator 与多个专职 Worker 通过共享留言板协同推进复杂工程任务，支持工作树隔离、实时模型切换与渐进式进度总览。",
              "Coordinate a team of specialized agents through a shared message board, isolated worktrees, live model switching, and structured overview threads.",
            )}
          </p>
          <Button onClick={onOpenNewSwarm}>
            <Plus data-icon="inline-start" />
            {t("新建 Swarm", "New Swarm")}
          </Button>
        </div>
      </div>
    );
  }

  const commitTitle = async (): Promise<void> => {
    const trimmed = titleDraft.trim();
    setEditingTitle(false);
    if (!trimmed || trimmed === summary.title) return;
    setActionError(undefined);
    try {
      const res = await runSwarmAction({
        kind: "title",
        swarmId: summary.id,
        title: trimmed,
      });
      applyActionResult(res);
    } catch (err) {
      setActionError(displayError(err));
    }
  };

  const archiveSwarm = async (): Promise<void> => {
    if (actionBusy) return;
    setActionBusy(true);
    setActionError(undefined);
    try {
      const res = await runSwarmAction({
        kind: "archive",
        swarmId: summary.id,
      });
      applyActionResult(res);
    } catch (err) {
      setActionError(displayError(err));
    } finally {
      setActionBusy(false);
    }
  };

  const deleteSwarm = async (): Promise<void> => {
    if (actionBusy) return;
    setActionBusy(true);
    setActionError(undefined);
    try {
      const res = await runSwarmAction({
        kind: "delete",
        swarmId: summary.id,
      });
      onSwarmsUpdated(res.swarms ?? swarms.filter((s) => s.id !== summary.id));
      setDeleteDialogOpen(false);
      onSelectSwarm(undefined);
    } catch (err) {
      setActionError(displayError(err));
    } finally {
      setActionBusy(false);
    }
  };

  const handleSelectMember = (name: string): void => {
    setSelectedMemberName(name);
    setInspectorOpen(true);
  };

  return (
    <div className="swarm-pane" data-testid="swarm-mode-pane">
      <header className="swarm-header">
        <div className="swarm-header-left">
          {onBackToSessions && (
            <Button
              variant="ghost"
              size="sm"
              className="swarm-back-btn"
              onClick={onBackToSessions}
              title={t("返回会话工作区", "Back to workspace sessions")}
            >
              <ArrowLeft className="size-3.5" />
              <span>{t("返回会话", "Back to sessions")}</span>
            </Button>
          )}
          {editingTitle ? (
            <Input
              autoFocus
              className="swarm-title-input"
              value={titleDraft}
              onChange={(e) => setTitleDraft(e.target.value)}
              onBlur={() => void commitTitle()}
              onKeyDown={(e) => {
                if (e.key === "Enter") void commitTitle();
                if (e.key === "Escape") setEditingTitle(false);
              }}
            />
          ) : (
            <button
              type="button"
              className="swarm-title-trigger"
              title={t("点击重命名 Swarm", "Rename swarm")}
              onClick={() => {
                setTitleDraft(summary.title);
                setEditingTitle(true);
              }}
            >
              <span className="truncate">{summary.title}</span>
              <Pencil className="size-3" />
            </button>
          )}

          <span className="swarm-workspace-pill" title={summary.workspace}>
            <FolderKanban className="size-3 shrink-0" />
            <span className="truncate">{pathBasename(summary.workspace)}</span>
          </span>

          <div className="swarm-live-counters">
            <span className="swarm-counter-pill" data-kind="working">
              <span className="swarm-sidebar-dot" data-state="working" />
              {t(`${summary.workingCount} 工作中`, `${summary.workingCount} working`)}
            </span>
            <span className="swarm-counter-pill" data-kind="waiting">
              <span className="swarm-sidebar-dot" data-state="waiting" />
              {t(`${summary.waitingCount} 等待中`, `${summary.waitingCount} waiting`)}
            </span>
          </div>
        </div>

        <div
          className="swarm-view-tabs"
          role="tablist"
          aria-label={t("Swarm 视图", "Swarm view")}
        >
          <button
            type="button"
            role="tab"
            aria-selected={centerTab === "overview"}
            data-active={centerTab === "overview" ? "true" : "false"}
            className="swarm-view-tab"
            onClick={() => setCenterTab("overview")}
          >
            <LayoutGrid className="size-3.5" />
            <span>{t("总览", "Overview")}</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={centerTab === "board"}
            data-active={centerTab === "board" ? "true" : "false"}
            className="swarm-view-tab"
            onClick={() => setCenterTab("board")}
          >
            <MessageSquare className="size-3.5" />
            <span>{t("留言板", "Board")}</span>
            {summary.postCount > 0 && (
              <span className="rounded-full bg-primary/15 px-1.5 text-[10px] font-semibold text-primary">
                {summary.postCount}
              </span>
            )}
          </button>
        </div>

        <div className="swarm-header-actions">
          <Button
            variant="secondary"
            size="sm"
            onClick={() => setAddWorkerOpen(true)}
            disabled={summary.status === "archived"}
          >
            <Plus data-icon="inline-start" />
            {t("添加 Worker", "Add Worker")}
          </Button>
          <Button
            variant={inspectorOpen ? "secondary" : "ghost"}
            size="icon-sm"
            aria-pressed={inspectorOpen}
            aria-label={t("切换成员检查器", "Toggle member inspector")}
            title={t("切换成员检查器", "Toggle member inspector")}
            onClick={() => setInspectorOpen((prev) => !prev)}
          >
            <PanelRight className="size-4" />
          </Button>
          {summary.status !== "archived" && (
            <Button
              variant="ghost"
              size="icon-sm"
              disabled={actionBusy}
              aria-label={t("归档 Swarm", "Archive swarm")}
              title={t("归档 Swarm", "Archive swarm")}
              onClick={() => void archiveSwarm()}
            >
              <Archive className="size-4" />
            </Button>
          )}
          <Button
            variant="ghost"
            size="icon-sm"
            className="text-muted-foreground hover:text-destructive"
            disabled={actionBusy}
            aria-label={t("删除 Swarm", "Delete swarm")}
            title={t("删除 Swarm", "Delete swarm")}
            onClick={() => setDeleteDialogOpen(true)}
          >
            <Trash2 className="size-4" />
          </Button>
        </div>
      </header>

      {(actionError || detailState.error) && (
        <Alert variant="destructive" className="mx-3 mt-2">
          <AlertTitle>{t("操作失败", "Action failed")}</AlertTitle>
          <AlertDescription>{actionError ?? detailState.error}</AlertDescription>
        </Alert>
      )}

      {actionWarning && (
        <SwarmWarningBanner
          warning={actionWarning}
          onDismiss={() => setActionWarning(undefined)}
        />
      )}

      {!detail ? (
        <div className="boot-screen">
          <Spinner />
          <span>{t("正在加载 Swarm 详情…", "Loading swarm details…")}</span>
        </div>
      ) : (
        <div className="swarm-workbench">
          <SwarmRoster
            members={detail.members}
            selectedMemberName={inspectorOpen ? selectedMemberName : undefined}
            snapshot={snapshot}
            onSelectMember={handleSelectMember}
            onAddWorker={() => setAddWorkerOpen(true)}
            onSwitchModel={async (payload) => {
              const res = await runSwarmAction({
                kind: "model",
                swarmId: detail.swarm.id,
                ...payload,
              });
              applyActionResult(res);
            }}
            onKillMember={async (payload) => {
              const res = await runSwarmAction({
                kind: "kill",
                swarmId: detail.swarm.id,
                ...payload,
              });
              applyActionResult(res);
            }}
          />

          <main className="swarm-center-pane">
            {centerTab === "overview" ? (
              <SwarmOverview
                detail={detail}
                onSelectMember={handleSelectMember}
                onSwitchToBoard={() => setCenterTab("board")}
              />
            ) : (
              <SwarmBoard
                detail={detail}
                selectedChannel={selectedChannel}
                onSelectChannel={setSelectedChannel}
                onSelectMember={handleSelectMember}
                onPostMessage={async ({ channel, text }) => {
                  const res = await runSwarmAction({
                    kind: "post",
                    swarmId: detail.swarm.id,
                    ...(channel ? { channel } : {}),
                    author: "user",
                    text,
                  });
                  applyActionResult(res);
                  if (!res.swarm) {
                    await detailState.refresh();
                  }
                }}
                onCreateChannel={async ({ channel, topic }) => {
                  const res = await runSwarmAction({
                    kind: "channel",
                    swarmId: detail.swarm.id,
                    op: "create",
                    channel,
                    ...(topic ? { topic } : {}),
                  });
                  applyActionResult(res);
                  if (!res.swarm) {
                    await detailState.refresh();
                  }
                }}
              />
            )}
          </main>

          {inspectorOpen && selectedMember && (
            <SwarmMemberInspector
              member={selectedMember}
              snapshot={snapshot}
              onClose={() => setInspectorOpen(false)}
              onOpenFullSession={onOpenFullSession}
            />
          )}
        </div>
      )}

      {detail && (
        <AddWorkerDialog
          open={addWorkerOpen}
          swarmId={detail.swarm.id}
          members={detail.members}
          channels={detail.channels}
          snapshot={snapshot}
          onOpenChange={setAddWorkerOpen}
          onAddWorker={async (payload) => {
            const res = await runSwarmAction(payload);
            applyActionResult(res);
            if (!res.swarm) await detailState.refresh();
          }}
        />
      )}

      <Dialog
        open={deleteDialogOpen}
        onOpenChange={(next) => {
          if (!actionBusy) setDeleteDialogOpen(next);
        }}
      >
        <DialogContent className="sm:max-w-sm">
          <DialogHeader>
            <DialogTitle>{t("确认删除 Swarm？", "Delete this Swarm?")}</DialogTitle>
            <DialogDescription>
              {t(
                `将移除 “${summary.title}” 及其消息板记录。`,
                `This removes “${summary.title}” and its board records.`,
              )}
            </DialogDescription>
          </DialogHeader>
          <DialogFooter>
            <Button
              variant="outline"
              disabled={actionBusy}
              onClick={() => setDeleteDialogOpen(false)}
            >
              {t("取消", "Cancel")}
            </Button>
            <Button
              variant="destructive"
              disabled={actionBusy}
              onClick={() => void deleteSwarm()}
            >
              {actionBusy && <Spinner data-icon="inline-start" />}
              {t("删除", "Delete")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
