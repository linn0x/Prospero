import { useEffect, useMemo, useState } from "react";
import {
  Boxes,
  ExternalLink,
  LayoutGrid,
  MessageSquare,
  Plus,
  Users,
} from "lucide-react";
import type {
  DesktopSnapshot,
  SessionInfo,
  SwarmActionResult,
} from "../../../shared/types";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { NativeSelect, NativeSelectOption } from "@/components/ui/native-select";
import { Spinner } from "@/components/ui/spinner";
import { useLocale } from "../locale";
import { displayError } from "../state";
import { AddWorkerDialog } from "./AddWorkerDialog";
import { SwarmBoard } from "./SwarmBoard";
import { SwarmWarningBanner } from "./SwarmModePane";
import { SwarmOverview } from "./SwarmOverview";
import { SwarmRoster } from "./SwarmRoster";
import { runSwarmAction, useSwarmDetail, useSwarms } from "./use-swarms";

type DockSwarmTab = "overview" | "board" | "roster";

function normalizeWorkspace(value: string | undefined): string {
  return (value ?? "").replaceAll("\\", "/").replace(/\/+$/, "").toLocaleLowerCase();
}

/** Compact sidecar Swarm workbench rendered inside the right ContextDock (`工具`). */
export function SwarmDockPane({
  session,
  root,
  snapshot,
  active,
  onOpenSwarm,
  onOpenNewSwarm,
  onOpenSession,
}: {
  session: SessionInfo | undefined;
  root: string;
  snapshot: DesktopSnapshot;
  active: boolean;
  onOpenSwarm?: ((swarmId: string) => void) | undefined;
  onOpenNewSwarm?: ((workspace?: string) => void) | undefined;
  onOpenSession?: ((sessionId: string) => void) | undefined;
}) {
  const { t } = useLocale();
  const supported =
    snapshot.daemon.running &&
    snapshot.daemon.capabilities?.includes("swarm.v1") === true &&
    typeof window.prospero?.swarmAction === "function";

  const swarmsState = useSwarms(supported, { active });
  const swarms = swarmsState.swarms;

  const targetWorkspace = root || session?.cwd || "";
  const preferredSwarmId = useMemo(() => {
    if (swarms.length === 0) return undefined;
    if (session) {
      const byCoordinator = swarms.find((item) => item.coordinatorSessionId === session.id);
      if (byCoordinator) return byCoordinator.id;
    }
    const normRoot = normalizeWorkspace(targetWorkspace);
    if (normRoot) {
      const byWorkspaceActive = swarms.find(
        (item) => item.status === "active" && normalizeWorkspace(item.workspace) === normRoot,
      );
      if (byWorkspaceActive) return byWorkspaceActive.id;
      const byWorkspaceAny = swarms.find(
        (item) => normalizeWorkspace(item.workspace) === normRoot,
      );
      if (byWorkspaceAny) return byWorkspaceAny.id;
    }
    return swarms.find((item) => item.status === "active")?.id ?? swarms[0]?.id;
  }, [session, swarms, targetWorkspace]);

  const [selectedSwarmId, setSelectedSwarmId] = useState<string | undefined>(preferredSwarmId);
  const [dockTab, setDockTab] = useState<DockSwarmTab>("overview");
  const [selectedChannel, setSelectedChannel] = useState<string>("all");
  const [addWorkerOpen, setAddWorkerOpen] = useState(false);
  const [actionError, setActionError] = useState<string | undefined>(undefined);
  const [actionWarning, setActionWarning] = useState<string | undefined>(undefined);

  useEffect(() => {
    if (!selectedSwarmId || !swarms.some((item) => item.id === selectedSwarmId)) {
      setSelectedSwarmId(preferredSwarmId);
    }
  }, [preferredSwarmId, selectedSwarmId, swarms]);

  const effectiveSwarmId =
    selectedSwarmId && swarms.some((item) => item.id === selectedSwarmId)
      ? selectedSwarmId
      : preferredSwarmId;

  const sessionSignature = useMemo(
    () =>
      snapshot.daemon.sessions
        .map((s) => `${s.id}:${s.status}:${s.pendingPermissions ?? 0}:${s.pendingQuestions ?? 0}`)
        .slice(0, 60)
        .join("|"),
    [snapshot.daemon.sessions],
  );

  const detailState = useSwarmDetail(effectiveSwarmId, supported, {
    active: active && Boolean(effectiveSwarmId),
    sessionSignature,
  });

  const detail = detailState.detail;
  const summary = detailState.swarm ?? swarms.find((item) => item.id === effectiveSwarmId);

  useEffect(() => {
    setSelectedChannel("all");
    setActionError(undefined);
    setActionWarning(undefined);
  }, [effectiveSwarmId]);

  const applyActionResult = (res: Pick<SwarmActionResult, "swarm" | "swarms" | "warning">) => {
    if (res.swarm) detailState.applyDetail(res.swarm, false);
    if (res.swarms) swarmsState.applySwarms(res.swarms);
    const nextWarning = res.warning?.trim();
    if (nextWarning) setActionWarning(nextWarning);
  };

  if (!supported) {
    return (
      <div className="swarm-dock-pane" data-testid="swarm-dock-pane">
        <div className="dock-empty">
          <Boxes />
          <strong>{t("Swarm 暂不可用", "Swarm unavailable")}</strong>
          <p>
            {t(
              "需要连接支持 swarm.v1 的 Rust daemon。",
              "Connect a Rust daemon with swarm.v1 support.",
            )}
          </p>
        </div>
      </div>
    );
  }

  if (swarmsState.phase === "loading_initial" && swarms.length === 0) {
    return (
      <div className="swarm-dock-pane" data-testid="swarm-dock-pane">
        <div className="dock-empty" role="status">
          <Spinner />
          <span>{t("正在加载 Swarm…", "Loading Swarms…")}</span>
        </div>
      </div>
    );
  }

  if (!effectiveSwarmId || !summary) {
    return (
      <div className="swarm-dock-pane" data-testid="swarm-dock-pane">
        <div className="dock-empty">
          <Boxes />
          <strong>{t("当前暂无 Swarm", "No Swarms yet")}</strong>
          <p>
            {t(
              "在当前工作区启动一个多 Agent Swarm 协同看板，并行拆解并验证任务。",
              "Start a multi-agent Swarm board in this workspace to coordinate parallel workers.",
            )}
          </p>
          {onOpenNewSwarm && (
            <Button size="sm" onClick={() => onOpenNewSwarm(targetWorkspace || undefined)}>
              <Plus data-icon="inline-start" />
              {t("新建 Swarm", "New Swarm")}
            </Button>
          )}
        </div>
      </div>
    );
  }

  const handleSelectMember = (name: string): void => {
    const member = detail?.members.find((m) => m.name === name);
    if (member?.sessionId && onOpenSession) {
      onOpenSession(member.sessionId);
    }
  };

  return (
    <div className="swarm-dock-pane" data-testid="swarm-dock-pane">
      <div className="swarm-dock-header">
        <div className="swarm-dock-selector">
          <Boxes className="size-3.5 shrink-0 text-primary" />
          <NativeSelect
            size="sm"
            aria-label={t("选择 Swarm", "Select Swarm")}
            value={effectiveSwarmId}
            onChange={(event) => setSelectedSwarmId(event.target.value)}
          >
            {swarms.map((item) => (
              <NativeSelectOption key={item.id} value={item.id}>
                {item.title}
              </NativeSelectOption>
            ))}
          </NativeSelect>
          <span className="swarm-dock-counts">
            {summary.workingCount}/{summary.memberCount}
          </span>
        </div>
        <div className="swarm-dock-actions">
          <Button
            size="xs"
            variant="secondary"
            disabled={summary.status === "archived" || !detail}
            onClick={() => setAddWorkerOpen(true)}
          >
            <Plus data-icon="inline-start" />
            {t("Worker", "Worker")}
          </Button>
          {onOpenNewSwarm && (
            <Button
              size="icon-xs"
              variant="ghost"
              aria-label={t("新建 Swarm", "New Swarm")}
              title={t("新建 Swarm", "New Swarm")}
              onClick={() => onOpenNewSwarm(targetWorkspace || undefined)}
            >
              <Boxes className="size-3.5" />
            </Button>
          )}
          {onOpenSwarm && (
            <Button
              size="icon-xs"
              variant="ghost"
              aria-label={t("在工作区全屏打开 Swarm", "Open Swarm in workspace")}
              title={t("在工作区全屏打开 Swarm", "Open Swarm in workspace")}
              onClick={() => onOpenSwarm(summary.id)}
            >
              <ExternalLink className="size-3.5" />
            </Button>
          )}
        </div>
      </div>

      <div className="swarm-dock-tabs" role="tablist" aria-label={t("Swarm 工具视图", "Swarm dock views")}>
        <button
          type="button"
          role="tab"
          aria-selected={dockTab === "overview"}
          data-active={dockTab === "overview" ? "true" : "false"}
          className="swarm-view-tab"
          onClick={() => setDockTab("overview")}
        >
          <LayoutGrid className="size-3.5" />
          <span>{t("总览", "Overview")}</span>
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={dockTab === "board"}
          data-active={dockTab === "board" ? "true" : "false"}
          className="swarm-view-tab"
          onClick={() => setDockTab("board")}
        >
          <MessageSquare className="size-3.5" />
          <span>{t("留言板", "Board")}</span>
          <span className="swarm-view-tab-count">{summary.postCount}</span>
        </button>
        <button
          type="button"
          role="tab"
          aria-selected={dockTab === "roster"}
          data-active={dockTab === "roster" ? "true" : "false"}
          className="swarm-view-tab"
          onClick={() => setDockTab("roster")}
        >
          <Users className="size-3.5" />
          <span>{t("成员", "Roster")}</span>
          <span className="swarm-view-tab-count">{summary.memberCount}</span>
        </button>
      </div>

      {(actionError || detailState.error) && (
        <Alert variant="destructive" className="mx-2 mt-2">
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
        <div className="dock-empty" role="status">
          <Spinner />
          <span>{t("正在加载 Swarm 详情…", "Loading swarm details…")}</span>
        </div>
      ) : (
        <div className="swarm-dock-body">
          {dockTab === "overview" && (
            <SwarmOverview
              detail={detail}
              onSelectMember={handleSelectMember}
              onSwitchToBoard={() => setDockTab("board")}
            />
          )}
          {dockTab === "board" && (
            <SwarmBoard
              detail={detail}
              selectedChannel={selectedChannel}
              onSelectChannel={setSelectedChannel}
              onSelectMember={handleSelectMember}
              onPostMessage={async ({ channel, text }) => {
                setActionError(undefined);
                try {
                  const res = await runSwarmAction({
                    kind: "post",
                    swarmId: detail.swarm.id,
                    ...(channel ? { channel } : {}),
                    author: "user",
                    text,
                  });
                  applyActionResult(res);
                  if (!res.swarm) await detailState.refresh();
                } catch (err) {
                  setActionError(displayError(err));
                }
              }}
              onCreateChannel={async ({ channel, topic }) => {
                setActionError(undefined);
                try {
                  const res = await runSwarmAction({
                    kind: "channel",
                    swarmId: detail.swarm.id,
                    op: "create",
                    channel,
                    ...(topic ? { topic } : {}),
                  });
                  applyActionResult(res);
                  if (!res.swarm) await detailState.refresh();
                } catch (err) {
                  setActionError(displayError(err));
                }
              }}
            />
          )}
          {dockTab === "roster" && (
            <SwarmRoster
              members={detail.members}
              selectedMemberName={undefined}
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
    </div>
  );
}
