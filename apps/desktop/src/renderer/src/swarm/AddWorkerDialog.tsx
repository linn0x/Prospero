import { useEffect, useMemo, useState } from "react";
import { UserPlus } from "lucide-react";
import type {
  DesktopSnapshot,
  SwarmAction,
  SwarmChannel,
  SwarmMember,
  SwarmWorkspaceMode,
} from "../../../shared/types";
import {
  defaultSessionLaunchAccountId,
  sessionLaunchAccounts,
} from "../../../shared/session-launch-options";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Field, FieldDescription, FieldLabel } from "@/components/ui/field";
import { Input } from "@/components/ui/input";
import { NativeSelect, NativeSelectOption } from "@/components/ui/native-select";
import { Spinner } from "@/components/ui/spinner";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { useLocale } from "../locale";
import { SourceSelector } from "../model-sources/SourceSelector";
import {
  selectedSourceRoute,
  type SourceRuntimeAgent,
  type SourceSelection,
} from "../model-sources/source-state";
import { useModelSources } from "../model-sources/use-model-sources";
import { displayError } from "../state";
import { LaunchModelFields, useLaunchModels } from "../workspace/LaunchModelFields";

type WorkerAgent = "codex" | "claude" | "agy" | "deepseek" | "opencode" | "pi";
type ShardingMode = "single" | "copies" | "tasks";

const WORKER_AGENTS: ReadonlyArray<{ id: WorkerAgent; label: string }> = [
  { id: "codex", label: "Codex" },
  { id: "claude", label: "Claude Code" },
  { id: "agy", label: "Antigravity (AGY)" },
  { id: "deepseek", label: "DeepSeek Harness" },
  { id: "pi", label: "Pi" },
  { id: "opencode", label: "OpenCode" },
];

function toSourceAgent(agent: WorkerAgent): SourceRuntimeAgent {
  return agent === "deepseek" ? "codex" : agent;
}

function normalizeWorkerName(raw: string): string {
  return raw
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, "-")
    .replace(/^[^a-z0-9]+/, "")
    .slice(0, 24);
}

/** Modal dialog for adding a worker (or sharded worker group) to an active Swarm. */
export function AddWorkerDialog({
  open,
  swarmId,
  members,
  channels,
  snapshot,
  onOpenChange,
  onAddWorker,
}: {
  open: boolean;
  swarmId: string;
  members: SwarmMember[];
  channels: SwarmChannel[];
  snapshot: DesktopSnapshot;
  onOpenChange: (open: boolean) => void;
  onAddWorker: (
    input: Extract<SwarmAction, { kind: "add" }>,
  ) => Promise<void>;
}) {
  const { t } = useLocale();
  const coordinator = members.find((m) => m.role === "coordinator");
  const defaultAgent = (
    ["codex", "claude", "agy", "deepseek", "opencode", "pi"].includes(
      coordinator?.agent ?? "",
    )
      ? coordinator?.agent
      : "codex"
  ) as WorkerAgent;

  const independentAccounts = useMemo(
    () =>
      snapshot.accounts.filter(
        (item) => !item["modelSource"] && !item["apiProfile"] && !item["apiProfileError"],
      ),
    [snapshot.accounts],
  );

  const [name, setName] = useState("");
  const [brief, setBrief] = useState("");
  const [workspaceMode, setWorkspaceMode] = useState<SwarmWorkspaceMode>("inherit");
  const [forkSource, setForkSource] = useState<string>("");
  const [shardingMode, setShardingMode] = useState<ShardingMode>("single");
  const [copiesCount, setCopiesCount] = useState("2");
  const [tasksText, setTasksText] = useState("");
  const [selectedChannels, setSelectedChannels] = useState<string[]>(["main"]);

  const [agent, setAgent] = useState<WorkerAgent>(defaultAgent);
  const [useSource, setUseSource] = useState(false);
  const [accountId, setAccountId] = useState<string | undefined>(
    coordinator?.accountId ?? defaultSessionLaunchAccountId(independentAccounts, defaultAgent),
  );
  const [model, setModel] = useState<string | undefined>(coordinator?.model ?? undefined);
  const [customModel, setCustomModel] = useState("");
  const [effort, setEffort] = useState<string | undefined>(coordinator?.effort ?? undefined);
  const [selection, setSelection] = useState<SourceSelection | undefined>(undefined);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | undefined>(undefined);

  const sourceState = useModelSources(open && useSource);
  const sourceAgent = toSourceAgent(agent);
  const launchAccounts = useMemo(
    () => sessionLaunchAccounts(independentAccounts, agent),
    [agent, independentAccounts],
  );

  useEffect(() => {
    if (!open) return;
    setError(undefined);
    setAgent(defaultAgent);
    setModel(coordinator?.model ?? undefined);
    setEffort(coordinator?.effort ?? undefined);
    setSelectedChannels(["main"]);
  }, [coordinator?.effort, coordinator?.model, defaultAgent, open]);

  useEffect(() => {
    if (!open || useSource) return;
    if (!accountId || !launchAccounts.some((item) => item.id === accountId)) {
      setAccountId(defaultSessionLaunchAccountId(independentAccounts, agent));
    }
  }, [accountId, agent, independentAccounts, launchAccounts, open, useSource]);

  const { models, loading: modelsLoading, error: modelsError, retry } = useLaunchModels({
    enabled: open && !useSource,
    agent,
    accountId,
    model,
    effort,
    onResolved: (resolved) => {
      setModel((current) => current ?? resolved.model);
      setEffort((current) => current ?? resolved.effort);
    },
  });

  const choice = selectedSourceRoute(sourceState.sources, selection, sourceAgent);
  const sanitizedName = normalizeWorkerName(name);
  const nameInvalid =
    !sanitizedName || sanitizedName === "all" || sanitizedName.startsWith("coordinator");

  const parsedTasks = useMemo(
    () =>
      tasksText
        .split(/\r?\n/)
        .map((line) => line.trim())
        .filter(Boolean),
    [tasksText],
  );
  const parsedCopies = Math.max(2, Math.min(16, Number.parseInt(copiesCount, 10) || 2));

  const effectiveModel = customModel.trim() || model;
  const canSubmit = Boolean(
    !busy &&
      !nameInvalid &&
      brief.trim() &&
      (shardingMode !== "tasks" || parsedTasks.length > 0) &&
      (!useSource || Boolean(choice)),
  );

  const availableChannels = useMemo(() => {
    const set = new Set<string>(["main"]);
    for (const ch of channels) {
      if (!ch.archived) set.add(ch.name);
    }
    return [...set];
  }, [channels]);

  const toggleChannel = (ch: string): void => {
    setSelectedChannels((current) =>
      current.includes(ch) ? current.filter((item) => item !== ch) : [...current, ch],
    );
  };

  const submit = async (): Promise<void> => {
    if (!canSubmit) return;
    setBusy(true);
    setError(undefined);
    try {
      await onAddWorker({
        kind: "add",
        swarmId,
        name: sanitizedName,
        brief: brief.trim(),
        agent: useSource ? sourceAgent : agent,
        workspace: workspaceMode,
        ...(forkSource ? { fork: forkSource } : {}),
        ...(shardingMode === "copies" ? { n: parsedCopies } : {}),
        ...(shardingMode === "tasks" ? { tasks: parsedTasks } : {}),
        ...(selectedChannels.length > 0 ? { channels: selectedChannels } : {}),
        ...(useSource && choice
          ? {
              sourceId: choice.source.id,
              routeId: choice.route.id,
              revision: choice.source.revision,
              model: choice.route.model,
              ...(effort ? { effort } : {}),
            }
          : {
              ...(accountId ? { accountId } : {}),
              ...(effectiveModel ? { model: effectiveModel } : {}),
              ...(effort ? { effort } : {}),
            }),
      });
      setName("");
      setBrief("");
      setTasksText("");
      setForkSource("");
      setShardingMode("single");
      onOpenChange(false);
    } catch (err) {
      setError(displayError(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={(next) => { if (!busy) onOpenChange(next); }}>
      <DialogContent className="sm:max-w-xl" data-testid="add-worker-dialog">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <UserPlus className="size-4 text-primary" />
            {t("添加 Swarm Worker", "Add Swarm Worker")}
          </DialogTitle>
          <DialogDescription>
            {t(
              "为成员指定职责名、任务简报（Brief）、工作区隔离方式及模型运行时。",
              "Assign a roster name, brief, workspace isolation mode, and runtime model.",
            )}
          </DialogDescription>
        </DialogHeader>

        <div className="grid gap-3.5 py-1">
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <Field>
              <FieldLabel htmlFor="add-worker-name">{t("成员代号", "Roster Name")}</FieldLabel>
              <Input
                id="add-worker-name"
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="e.g. backend-api, verifier, ui"
                disabled={busy}
              />
              {name.trim() && sanitizedName !== name.trim() && (
                <FieldDescription>
                  {t(`将规范化为 @${sanitizedName}`, `Normalized as @${sanitizedName}`)}
                </FieldDescription>
              )}
            </Field>

            <Field>
              <FieldLabel htmlFor="add-worker-workspace">
                {t("工作区模式", "Workspace Mode")}
              </FieldLabel>
              <NativeSelect
                id="add-worker-workspace"
                value={workspaceMode}
                onChange={(e) => setWorkspaceMode(e.target.value as SwarmWorkspaceMode)}
                disabled={busy}
              >
                <NativeSelectOption value="inherit">
                  inherit — {t("共享工作区（读/验收）", "Shared workspace")}
                </NativeSelectOption>
                <NativeSelectOption value="share">
                  share — {t("独立工作树（并行改动）", "Isolated share worktree")}
                </NativeSelectOption>
                <NativeSelectOption value="branch">
                  branch — {t("独立分支克隆", "Isolated branch clone")}
                </NativeSelectOption>
              </NativeSelect>
            </Field>
          </div>

          <Field>
            <FieldLabel htmlFor="add-worker-brief">{t("任务简报 (Brief)", "Brief")}</FieldLabel>
            <Textarea
              id="add-worker-brief"
              rows={3}
              value={brief}
              onChange={(e) => setBrief(e.target.value)}
              placeholder={t(
                "说明该 Worker 负责的文件/范围、禁止修改项以及完成标准…",
                "Define ownership, boundaries, and what done looks like…",
              )}
              disabled={busy}
            />
          </Field>

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <Field>
              <FieldLabel htmlFor="add-worker-fork">
                {t("Fork 上下文来源（可选）", "Fork from member (optional)")}
              </FieldLabel>
              <NativeSelect
                id="add-worker-fork"
                value={forkSource}
                onChange={(e) => setForkSource(e.target.value)}
                disabled={busy}
              >
                <NativeSelectOption value="">
                  {t("全新会话（推荐）", "Fresh session (default)")}
                </NativeSelectOption>
                {members
                  .filter((m) => m.state !== "killed")
                  .map((m) => (
                    <NativeSelectOption key={m.name} value={m.name}>
                      @{m.name} ({m.role})
                    </NativeSelectOption>
                  ))}
              </NativeSelect>
            </Field>

            <Field>
              <FieldLabel htmlFor="add-worker-sharding">
                {t("分片模式", "Sharding")}
              </FieldLabel>
              <NativeSelect
                id="add-worker-sharding"
                value={shardingMode}
                onChange={(e) => setShardingMode(e.target.value as ShardingMode)}
                disabled={busy}
              >
                <NativeSelectOption value="single">{t("单个 Worker", "Single worker")}</NativeSelectOption>
                <NativeSelectOption value="copies">{t("多副本并行 (n)", "Homogeneous copies (n)")}</NativeSelectOption>
                <NativeSelectOption value="tasks">{t("按任务列表分片 (tasks)", "Sharded task list (tasks)")}</NativeSelectOption>
              </NativeSelect>
            </Field>
          </div>

          {shardingMode === "copies" && (
            <Field>
              <FieldLabel htmlFor="add-worker-n">
                {t("副本数量 (n)", "Worker count (n)")}
              </FieldLabel>
              <Input
                id="add-worker-n"
                type="number"
                min={2}
                max={16}
                value={copiesCount}
                onChange={(e) => setCopiesCount(e.target.value)}
                disabled={busy}
              />
            </Field>
          )}

          {shardingMode === "tasks" && (
            <Field>
              <FieldLabel htmlFor="add-worker-tasks">
                {t("分片目标（每行一个，生成 <name>-1..k）", "Task targets (one per line)")}
              </FieldLabel>
              <Textarea
                id="add-worker-tasks"
                rows={3}
                value={tasksText}
                onChange={(e) => setTasksText(e.target.value)}
                placeholder={"apps/daemon-rs/src/swarm.rs\napps/desktop/src/shared/swarm.ts"}
                disabled={busy}
              />
            </Field>
          )}

          {availableChannels.length > 0 && (
            <div className="grid gap-1.5">
              <span className="text-xs font-medium">{t("订阅频道", "Subscribe Channels")}</span>
              <div className="flex flex-wrap gap-1.5">
                {availableChannels.map((ch) => {
                  const active = selectedChannels.includes(ch);
                  return (
                    <button
                      key={ch}
                      type="button"
                      className="swarm-channel-pill"
                      data-active={active ? "true" : "false"}
                      onClick={() => toggleChannel(ch)}
                    >
                      #{ch}
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          <div className="grid gap-3 rounded-xl border border-border bg-muted/30 p-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <span className="text-xs font-semibold">
                {t("Worker 运行模型", "Worker Runtime")}
              </span>
              <label className="flex items-center gap-2 text-xs text-muted-foreground">
                <Switch
                  checked={useSource}
                  onCheckedChange={(checked) => setUseSource(checked)}
                  disabled={busy}
                />
                <span>{t("使用 API 模型源", "Use Model Source")}</span>
              </label>
            </div>

            <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <Field>
                <FieldLabel htmlFor="add-worker-agent">Agent</FieldLabel>
                <NativeSelect
                  id="add-worker-agent"
                  value={agent}
                  onChange={(e) => {
                    const next = e.target.value as WorkerAgent;
                    setAgent(next);
                    setModel(undefined);
                    setEffort(undefined);
                  }}
                  disabled={busy}
                >
                  {WORKER_AGENTS.map((item) => (
                    <NativeSelectOption key={item.id} value={item.id}>
                      {item.label}
                    </NativeSelectOption>
                  ))}
                </NativeSelect>
              </Field>

              {!useSource && launchAccounts.length > 0 && (
                <Field>
                  <FieldLabel htmlFor="add-worker-account">{t("账号", "Account")}</FieldLabel>
                  <NativeSelect
                    id="add-worker-account"
                    value={accountId ?? ""}
                    onChange={(e) => setAccountId(e.target.value || undefined)}
                    disabled={busy}
                  >
                    {launchAccounts.map((acc) => (
                      <NativeSelectOption key={acc.id} value={acc.id}>
                        {acc.name}
                      </NativeSelectOption>
                    ))}
                  </NativeSelect>
                </Field>
              )}
            </div>

            {useSource ? (
              <SourceSelector
                sources={sourceState.sources}
                loading={sourceState.loading}
                error={sourceState.error}
                value={selection}
                agent={sourceAgent}
                effort={effort}
                onEffortChange={setEffort}
                onChange={setSelection}
                onRefresh={() => void sourceState.refresh()}
                disabled={busy}
              />
            ) : (
              <LaunchModelFields
                agent={agent}
                models={models}
                model={model}
                effort={effort}
                loading={modelsLoading}
                disabled={busy}
                error={modelsError}
                onRetry={retry}
                onModelChange={(nextModel, nextEffort) => {
                  setModel(nextModel);
                  setEffort(nextEffort);
                }}
                onEffortChange={setEffort}
                alwaysShowModelField
                customModel={customModel}
                onCustomModelChange={setCustomModel}
              />
            )}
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
          <Button disabled={!canSubmit} onClick={() => void submit()}>
            {busy && <Spinner data-icon="inline-start" />}
            {t("派发 Worker", "Add Worker")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
