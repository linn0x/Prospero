import { useEffect, useMemo, useState } from "react";
import {
  Boxes,
  Maximize2,
  Plus,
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
import { SwarmBlackboard } from "./SwarmBlackboard";
import { SwarmBoard } from "./SwarmBoard";
import { SwarmWarningBanner } from "./SwarmModePane";
import { SwarmOverview } from "./SwarmOverview";
import { SwarmRoster } from "./SwarmRoster";
import { runSwarmAction, useSwarmDetail, useSwarms } from "./use-swarms";

type DockSwarmTab = "blackboard" | "overview" | "board" | "roster";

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

  const isBlackboard = summary?.mode === "blackboard" || Boolean(detail?.blackboard);

  useEffect(() => {
    if (isBlackboard) {
      setDockTab("blackboard");
    } else {
      setDockTab((prev) => (prev === "blackboard" ? "overview" : prev));
    }
  }, [effectiveSwarmId, isBlackboard]);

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
        <div className="swarm-dock-empty" data-testid="swarm-dock-empty">
          <div className="swarm-dock-empty-title">
            <Boxes className="size-3.5 text-muted-foreground" />
            <span>{t("暂无 Swarm", "No active Swarm")}</span>
          </div>
          <p className="swarm-dock-empty-hint">
            {t(
              "新建编队，或直接在对话中让 Agent 运行 prospero swarm 启动。",
              "Create a swarm or ask an agent in chat to run prospero swarm.",
            )}
          </p>
          {onOpenNewSwarm && (
            <Button
              size="xs"
              variant="secondary"
              className="w-fit"
              onClick={() => onOpenNewSwarm(targetWorkspace || undefined)}
            >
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
      <div className="swarm-dock-bar" data-testid="swarm-dock-bar">
        <div className="swarm-dock-tablist" role="tablist" aria-label={t("Swarm 工具视图", "Swarm dock views")}>
          {isBlackboard && (
            <button
              type="button"
              role="tab"
              aria-selected={dockTab === "blackboard"}
              data-active={dockTab === "blackboard" ? "true" : "false"}
              className="swarm-dock-tab"
              onClick={() => setDockTab("blackboard")}
            >
              <span>{t("黑板", "Graph")}</span>
            </button>
          )}
          <button
            type="button"
            role="tab"
            aria-selected={dockTab === "overview"}
            data-active={dockTab === "overview" ? "true" : "false"}
            className="swarm-dock-tab"
            onClick={() => setDockTab("overview")}
          >
            <span>{t("总览", "Overview")}</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={dockTab === "board"}
            data-active={dockTab === "board" ? "true" : "false"}
            className="swarm-dock-tab"
            onClick={() => setDockTab("board")}
          >
            <span>{t("留言板", "Board")}</span>
            {summary.postCount > 0 && (
              <span className="swarm-dock-tab-count">{summary.postCount}</span>
            )}
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={dockTab === "roster"}
            data-active={dockTab === "roster" ? "true" : "false"}
            className="swarm-dock-tab"
            onClick={() => setDockTab("roster")}
          >
            <span>{t("成员", "Roster")}</span>
            <span className="swarm-dock-tab-count">{summary.memberCount}</span>
          </button>
        </div>

        <div className="swarm-dock-actions">
          {swarms.length > 1 && (
            <NativeSelect
              size="sm"
              className="swarm-dock-select"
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
          )}
          {!isBlackboard && (
            <Button
              size="icon-xs"
              variant="ghost"
              disabled={summary.status === "archived" || !detail}
              aria-label={t("添加 Worker", "Add Worker")}
              title={t("添加 Worker", "Add Worker")}
              onClick={() => setAddWorkerOpen(true)}
            >
              <Plus className="size-3.5" />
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
              <Maximize2 className="size-3.5" />
            </Button>
          )}
        </div>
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
          {dockTab === "blackboard" && isBlackboard && (
            <SwarmBlackboard
              detail={detail}
              compact
              onOpenSession={onOpenSession}
              onAction={async (action) => {
                setActionError(undefined);
                try {
                  const res = await runSwarmAction(action);
                  applyActionResult(res);
                  if (!res.swarm) await detailState.refresh();
                } catch (err) {
                  setActionError(displayError(err));
                }
              }}
            />
          )}
          {dockTab === "overview" && (
            <SwarmOverview
              detail={detail}
              compact
              onSelectMember={handleSelectMember}
              onSwitchToBoard={() => setDockTab("board")}
            />
          )}
          {dockTab === "board" && (
            <SwarmBoard
              detail={detail}
              compact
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
              compact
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
