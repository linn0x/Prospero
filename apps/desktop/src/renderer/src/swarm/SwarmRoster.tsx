import { useEffect, useMemo, useState } from "react";
import {
  AlertTriangle,
  Cpu,
  GitBranch,
  Plus,
  RefreshCw,
  Skull,
  Trash2,
} from "lucide-react";
import type {
  AgentModel,
  DesktopSnapshot,
  SwarmMember,
} from "../../../shared/types";
import { AgentLogo } from "../AgentLogo";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { NativeSelect, NativeSelectOption } from "@/components/ui/native-select";
import { Spinner } from "@/components/ui/spinner";
import { useLocale } from "../locale";
import { displayError } from "../state";
import { LaunchModelFields, useLaunchModels } from "../workspace/LaunchModelFields";
import { runSwarmAction } from "./use-swarms";

function memberStateLabel(
  state: SwarmMember["state"],
  t: (zh: string, en: string) => string,
): string {
  switch (state) {
    case "working":
      return t("工作中", "Working");
    case "waiting":
      return t("等待中", "Waiting");
    case "stopped":
      return t("已停止", "Stopped");
    case "killed":
      return t("已终止", "Killed");
  }
}

function workspaceModeLabel(
  mode: SwarmMember["workspaceMode"],
  t: (zh: string, en: string) => string,
): string {
  switch (mode) {
    case "inherit":
      return t("共享目录", "inherit");
    case "share":
      return t("独立工作树", "share");
    case "branch":
      return t("独立分支", "branch");
  }
}

function shortModelLabel(model?: string | null): string {
  if (!model) return "default";
  return model.split("/").at(-1) || model;
}

/** Left roster pane showing pinned coordinator, grouped workers, inline model switch, and kill confirmation. */
export function SwarmRoster({
  members,
  compact = false,
  selectedMemberName,
  snapshot,
  onSelectMember,
  onSwitchModel,
  onKillMember,
  onAddWorker,
}: {
  members: SwarmMember[];
  compact?: boolean | undefined;
  selectedMemberName?: string | undefined;
  snapshot: DesktopSnapshot;
  onSelectMember: (name: string) => void;
  onSwitchModel: (input: {
    name: string;
    model: string;
    effort?: string;
    reason?: string;
  }) => Promise<void>;
  onKillMember: (input: {
    name: string;
    forceCleanupWorktree?: boolean;
  }) => Promise<void>;
  onAddWorker: () => void;
}) {
  const { t } = useLocale();
  const [modelTarget, setModelTarget] = useState<SwarmMember | undefined>(undefined);
  const [killTarget, setKillTarget] = useState<SwarmMember | undefined>(undefined);

  const coordinator = useMemo(
    () => members.find((m) => m.role === "coordinator"),
    [members],
  );

  const { ungroupedWorkers, groupedWorkers } = useMemo(() => {
    const workers = members.filter((m) => m.role !== "coordinator");
    const ungrouped: SwarmMember[] = [];
    const groups = new Map<string, SwarmMember[]>();
    for (const worker of workers) {
      const group = worker.groupName?.trim();
      if (!group) {
        ungrouped.push(worker);
      } else {
        const list = groups.get(group) ?? [];
        list.push(worker);
        groups.set(group, list);
      }
    }
    return {
      ungroupedWorkers: ungrouped,
      groupedWorkers: [...groups.entries()],
    };
  }, [members]);

  const renderMemberCard = (member: SwarmMember) => {
    const isSelected = selectedMemberName === member.name;
    const isKilled = member.state === "killed";
    const attentionCount =
      (member.pendingPermissions ?? 0) + (member.pendingQuestions ?? 0);

    return (
      <div
        key={member.name}
        className="swarm-member-card"
        data-selected={isSelected ? "true" : "false"}
        data-state={member.state}
        data-testid={`swarm-member-${member.name}`}
      >
        <div className="swarm-member-top">
          <button
            type="button"
            className="swarm-member-select-btn"
            aria-pressed={isSelected}
            onClick={() => onSelectMember(member.name)}
          >
            <span
              className="swarm-member-dot"
              data-state={member.state}
              title={memberStateLabel(member.state, t)}
            />
            <AgentLogo agent={member.agent} size={13} decorative />
            <span className="swarm-member-name">{member.name}</span>
            {member.role === "coordinator" && (
              <span className="swarm-member-role-tag">{t("协调者", "Coord")}</span>
            )}
            {member.role !== "coordinator" && attentionCount > 0 && (
              <Badge variant="destructive" className="h-4 px-1 text-[10px]">
                {attentionCount}
              </Badge>
            )}
          </button>

          {member.role === "worker" && !isKilled && (
            <button
              type="button"
              className="swarm-member-kill-btn"
              aria-label={t(`终止 ${member.name}`, `Kill ${member.name}`)}
              title="Kill"
              onClick={() => setKillTarget(member)}
            >
              <Trash2 className="size-3" />
            </button>
          )}
        </div>

        <div className="swarm-member-subrow">
          <button
            type="button"
            className="swarm-member-model-btn"
            disabled={isKilled}
            title={t(
              `切换模型（当前：${member.model ?? "默认"}）`,
              `Switch model (current: ${member.model ?? "default"})`,
            )}
            aria-label={t(`切换 ${member.name} 模型`, `Switch model for ${member.name}`)}
            onClick={() => setModelTarget(member)}
          >
            <Cpu className="size-2.5 shrink-0" />
            <span className="truncate">{shortModelLabel(member.model)}</span>
          </button>

          {member.workspaceMode !== "inherit" && (
            <span
              className="swarm-member-workspace-badge"
              data-mode={member.workspaceMode}
              title={member.workspacePath}
            >
              <GitBranch className="size-2.5" />
              {workspaceModeLabel(member.workspaceMode, t)}
            </span>
          )}

          {(member.state === "stopped" || member.state === "killed") && (
            <span className="text-[10.5px] text-muted-foreground">
              {memberStateLabel(member.state, t)}
            </span>
          )}

          {member.wakeMode === "anything" && (
            <span
              className="swarm-member-wake-badge"
              data-testid={`swarm-wake-${member.name}`}
              title={t(
                `监听所有频道消息（>= #${member.parkedSinceSeq ?? 0}）`,
                `Wake on any post (>= #${member.parkedSinceSeq ?? 0})`,
              )}
            >
              any
            </span>
          )}

          {typeof member.lastPostSeq === "number" && (
            <span
              className="swarm-member-seq-pill"
              title={t("最近发言序号", "Last posted board seq")}
            >
              #{member.lastPostSeq}
            </span>
          )}
        </div>
      </div>
    );
  };

  return (
    <aside
      className="swarm-roster-pane"
      data-compact={compact ? "true" : "false"}
      aria-label={t("成员花名册", "Swarm roster")}
    >
      {!compact && (
        <div className="swarm-roster-header" data-testid="swarm-roster-header">
          <div className="flex items-center gap-1.5">
            <span className="text-xs font-semibold text-foreground">
              {t("成员", "Roster")}
            </span>
            <span className="text-[11px] text-muted-foreground tabular-nums">
              {members.filter((m) => m.state !== "killed").length}
            </span>
          </div>
          <Button
            variant="ghost"
            size="icon-xs"
            aria-label={t("添加 Worker", "Add Worker")}
            title={t("添加 Worker", "Add Worker")}
            onClick={onAddWorker}
          >
            <Plus className="size-3.5" />
          </Button>
        </div>
      )}

      <div className="swarm-roster-scroll">
        {coordinator && (
          <section className="swarm-roster-section">
            <div className="swarm-roster-section-label">
              <span>{t("协调者", "Coordinator")}</span>
            </div>
            {renderMemberCard(coordinator)}
          </section>
        )}

        <section className="swarm-roster-section">
          <div className="swarm-roster-section-label">
            <span>{t("Workers", "Workers")}</span>
            <span>{members.filter((m) => m.role === "worker").length}</span>
          </div>

          {groupedWorkers.map(([groupName, groupMembers]) => (
            <div key={groupName} className="swarm-roster-group">
              <div className="swarm-roster-section-label">
                <span>@{groupName}</span>
                <span>{groupMembers.length}</span>
              </div>
              {groupMembers.map(renderMemberCard)}
            </div>
          ))}

          {ungroupedWorkers.map(renderMemberCard)}

          {members.filter((m) => m.role === "worker").length === 0 && (
            <div className="px-2 py-2 text-xs text-muted-foreground">
              {t("暂无 Worker", "No workers yet")}
            </div>
          )}
        </section>
      </div>

      {modelTarget && (
        <SwarmModelSwitchDialog
          open
          member={modelTarget}
          snapshot={snapshot}
          onOpenChange={(next) => {
            if (!next) setModelTarget(undefined);
          }}
          onConfirm={async (payload) => {
            await onSwitchModel(payload);
            setModelTarget(undefined);
          }}
        />
      )}

      {killTarget && (
        <SwarmKillConfirmDialog
          open
          member={killTarget}
          onOpenChange={(next) => {
            if (!next) setKillTarget(undefined);
          }}
          onConfirm={async (forceCleanupWorktree) => {
            await onKillMember({
              name: killTarget.name,
              ...(forceCleanupWorktree ? { forceCleanupWorktree: true } : {}),
            });
            setKillTarget(undefined);
          }}
        />
      )}
    </aside>
  );
}

export function SwarmModelSwitchDialog({
  open,
  member,
  snapshot: _snapshot,
  onOpenChange,
  onConfirm,
}: {
  open: boolean;
  member: SwarmMember;
  snapshot: DesktopSnapshot;
  onOpenChange: (open: boolean) => void;
  onConfirm: (payload: {
    name: string;
    model: string;
    effort?: string;
    reason?: string;
  }) => Promise<void>;
}) {
  const { t } = useLocale();
  const [model, setModel] = useState<string | undefined>(member.model ?? undefined);
  const [customModel, setCustomModel] = useState("");
  const [effort, setEffort] = useState<string | undefined>(member.effort ?? undefined);
  const [reason, setReason] = useState("");
  const [swarmCatalogModels, setSwarmCatalogModels] = useState<AgentModel[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | undefined>(undefined);

  const { models: launchModels, loading, error: catalogError, retry } = useLaunchModels({
    enabled: open,
    agent: member.agent,
    accountId: member.accountId ?? undefined,
    model,
    effort,
    onResolved: (resolved) => {
      setModel((current) => current ?? resolved.model);
      setEffort((current) => current ?? resolved.effort);
    },
  });

  useEffect(() => {
    if (!open || typeof window.prospero?.swarmAction !== "function") return;
    let cancelled = false;
    void runSwarmAction({ kind: "models", workspace: member.workspacePath })
      .then((res) => {
        if (cancelled) return;
        const agentEntry = res.models?.agents?.find(
          (entry) => entry.agent === member.agent,
        );
        if (!agentEntry?.models?.length) return;
        setSwarmCatalogModels(
          agentEntry.models.map((item) => ({
            id: item.id,
            label: item.label ?? item.id,
            description: item.description ?? "",
            supportedEfforts: item.supportedEfforts ?? [],
            ...(item.defaultEffort ? { defaultEffort: item.defaultEffort } : {}),
            ...(item.isDefault !== undefined ? { isDefault: item.isDefault } : {}),
          })),
        );
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [member.agent, member.workspacePath, open]);

  const models = launchModels.length > 0 ? launchModels : swarmCatalogModels;

  const effectiveModel = customModel.trim() || model?.trim() || "";

  const submit = async (): Promise<void> => {
    if (!effectiveModel || busy) return;
    setBusy(true);
    setError(undefined);
    try {
      await onConfirm({
        name: member.name,
        model: effectiveModel,
        ...(effort ? { effort } : {}),
        ...(reason.trim() ? { reason: reason.trim() } : {}),
      });
    } catch (err) {
      setError(displayError(err));
      setBusy(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={(next) => { if (!busy) onOpenChange(next); }}>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <AgentLogo agent={member.agent} size={16} decorative />
            {t(`切换 @${member.name} 的模型`, `Switch model for @${member.name}`)}
          </DialogTitle>
          <DialogDescription>
            {t(
              "保留成员对话上下文并切换到新模型，常用于配额不足或能力调整。",
              "Keep this member's conversation history while switching to another model.",
            )}
          </DialogDescription>
        </DialogHeader>

        <div className="grid gap-3 py-1">
          {models.length > 0 || loading || catalogError ? (
            <LaunchModelFields
              agent={member.agent}
              models={models as AgentModel[]}
              model={model}
              effort={effort}
              loading={loading}
              disabled={busy}
              error={catalogError}
              onRetry={retry}
              onModelChange={(nextModel, nextEffort) => {
                setModel(nextModel);
                setEffort(nextEffort);
              }}
              onEffortChange={setEffort}
              alwaysShowModelField
              customModel={customModel}
              onCustomModelChange={setCustomModel}
              customModelPlaceholder={t("或手动输入模型 ID", "Or enter custom model ID")}
            />
          ) : (
            <div className="grid gap-2">
              <label className="text-xs font-medium" htmlFor="swarm-switch-model-input">
                {t("目标模型", "Target model")}
              </label>
              <Input
                id="swarm-switch-model-input"
                value={customModel || model || ""}
                onChange={(e) => {
                  setCustomModel(e.target.value);
                  setModel(e.target.value);
                }}
                placeholder="e.g. claude-sonnet-4-5 / gpt-5.4"
                disabled={busy}
              />
              <label className="text-xs font-medium" htmlFor="swarm-switch-effort-select">
                {t("推理强度（可选）", "Reasoning effort (optional)")}
              </label>
              <NativeSelect
                id="swarm-switch-effort-select"
                value={effort ?? ""}
                onChange={(e) => setEffort(e.target.value || undefined)}
                disabled={busy}
              >
                <NativeSelectOption value="">{t("默认", "Default")}</NativeSelectOption>
                <NativeSelectOption value="low">low</NativeSelectOption>
                <NativeSelectOption value="medium">medium</NativeSelectOption>
                <NativeSelectOption value="high">high</NativeSelectOption>
              </NativeSelect>
            </div>
          )}

          <div className="grid gap-1.5">
            <label className="text-xs font-medium" htmlFor="swarm-switch-reason">
              {t("切换原因（可选，将记录在 Board）", "Reason (optional, posted on board)")}
            </label>
            <Input
              id="swarm-switch-reason"
              value={reason}
              onChange={(e) => setReason(e.target.value)}
              placeholder={t("例如：配额不足 / 复杂任务升级", "e.g. Quota exhausted / complex reasoning")}
              disabled={busy}
            />
          </div>

          {error && (
            <p className="text-xs text-destructive" role="alert">
              {error}
            </p>
          )}
        </div>

        <DialogFooter>
          <Button variant="outline" disabled={busy} onClick={() => onOpenChange(false)}>
            {t("取消", "Cancel")}
          </Button>
          <Button disabled={busy || !effectiveModel} onClick={() => void submit()}>
            {busy ? <Spinner data-icon="inline-start" /> : <RefreshCw data-icon="inline-start" />}
            {t("确认切换", "Switch model")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

export function SwarmKillConfirmDialog({
  open,
  member,
  onOpenChange,
  onConfirm,
}: {
  open: boolean;
  member: SwarmMember;
  onOpenChange: (open: boolean) => void;
  onConfirm: (forceCleanupWorktree: boolean) => Promise<void>;
}) {
  const { t } = useLocale();
  const [forceCleanup, setForceCleanup] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | undefined>(undefined);
  const hasWorktree = member.workspaceMode === "share" || member.workspaceMode === "branch";

  const handleConfirm = async (): Promise<void> => {
    if (busy) return;
    setBusy(true);
    setError(undefined);
    try {
      await onConfirm(forceCleanup);
    } catch (err) {
      setError(displayError(err));
      setBusy(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={(next) => { if (!busy) onOpenChange(next); }}>
      <DialogContent className="sm:max-w-md">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2 text-destructive">
            <Skull className="size-4" />
            {t(`确认永久终止 @${member.name}？`, `Permanently kill @${member.name}?`)}
          </DialogTitle>
          <DialogDescription>
            {t(
              "终止后无法恢复该成员会话；如需再次分工，需要新建 Worker。",
              "Killing a worker is permanent and cannot be undone.",
            )}
          </DialogDescription>
        </DialogHeader>

        <div className="grid gap-3 py-1 text-xs">
          {hasWorktree && (
            <div className="flex items-start gap-2.5 rounded-lg border border-destructive/30 bg-destructive/10 p-3 text-foreground">
              <AlertTriangle className="mt-0.5 size-4 shrink-0 text-destructive" />
              <div className="grid gap-1">
                <strong className="font-medium">
                  {t("隔离工作树清理提醒", "Isolated worktree cleanup")}
                </strong>
                <p className="text-muted-foreground">
                  {t(
                    `该成员拥有独立 ${member.workspaceMode} 工作副本，请确认其改动已合并或提交：`,
                    `This worker has its own ${member.workspaceMode} workspace. Ensure its changes are landed first:`,
                  )}
                </p>
                <code className="break-all rounded bg-background/80 px-1.5 py-0.5 font-mono text-[11px]">
                  {member.workspacePath}
                </code>
              </div>
            </div>
          )}

          {hasWorktree && (
            <label className="flex cursor-pointer items-center gap-2 rounded-lg border border-border bg-muted/40 px-3 py-2">
              <Checkbox
                checked={forceCleanup}
                onCheckedChange={(checked) => setForceCleanup(checked === true)}
                disabled={busy}
              />
              <span>
                {t(
                  "强制清理 Worktree（即使存在未提交改动）",
                  "Force cleanup worktree even if dirty",
                )}
              </span>
            </label>
          )}

          {error && (
            <p className="text-xs text-destructive" role="alert">
              {error}
            </p>
          )}
        </div>

        <DialogFooter>
          <Button variant="outline" disabled={busy} onClick={() => onOpenChange(false)}>
            {t("取消", "Cancel")}
          </Button>
          <Button variant="destructive" disabled={busy} onClick={() => void handleConfirm()}>
            {busy && <Spinner data-icon="inline-start" />}
            {t("确认终止", "Kill worker")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
