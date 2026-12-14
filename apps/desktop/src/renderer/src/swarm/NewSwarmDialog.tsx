import { useEffect, useMemo, useRef, useState } from "react";
import { Boxes } from "lucide-react";
import type { DesktopSnapshot, SwarmAction, SwarmMode } from "../../../shared/types";
import {
  defaultSessionLaunchAccountId,
  sessionLaunchAccounts,
  sessionLaunchWorkspaces,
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

type SwarmAgent = "codex" | "claude" | "agy" | "deepseek" | "opencode" | "pi";

const SWARM_AGENTS: ReadonlyArray<{ id: SwarmAgent; label: string }> = [
  { id: "codex", label: "Codex" },
  { id: "claude", label: "Claude Code" },
  { id: "agy", label: "Antigravity (AGY)" },
  { id: "deepseek", label: "DeepSeek Harness" },
  { id: "pi", label: "Pi" },
  { id: "opencode", label: "OpenCode" },
];

function toSourceAgent(agent: SwarmAgent): SourceRuntimeAgent {
  return agent === "deepseek" ? "codex" : agent;
}

/** Modal dialog for launching a new Swarm with goal, workspace, and Coordinator runtime config. */
export function NewSwarmDialog({
  open,
  snapshot,
  initialWorkspace,
  onOpenChange,
  onCreateSwarm,
}: {
  open: boolean;
  snapshot: DesktopSnapshot;
  initialWorkspace?: string | undefined;
  onOpenChange: (open: boolean) => void;
  onCreateSwarm: (
    input: Extract<SwarmAction, { kind: "create" }>,
  ) => Promise<void>;
}) {
  const { t } = useLocale();
  const workspaces = useMemo(() => sessionLaunchWorkspaces(snapshot), [snapshot]);
  const independentAccounts = useMemo(
    () =>
      snapshot.accounts.filter(
        (item) => !item["modelSource"] && !item["apiProfile"] && !item["apiProfileError"],
      ),
    [snapshot.accounts],
  );

  const [mode, setMode] = useState<SwarmMode>("collaborative");
  const [title, setTitle] = useState("");
  const [goal, setGoal] = useState("");
  const [origin, setOrigin] = useState("");
  const [initialHint, setInitialHint] = useState("");
  const [monitorEnabled, setMonitorEnabled] = useState(true);
  const [bootstrapEnabled, setBootstrapEnabled] = useState(true);
  const [maxConcurrency, setMaxConcurrency] = useState(3);
  const [exploreAgent, setExploreAgent] = useState<string>("");
  const [exploreModel, setExploreModel] = useState("");
  const [workspace, setWorkspace] = useState(() => {
    if (initialWorkspace) {
      return workspaces.some((ws) => ws.path === initialWorkspace)
        ? initialWorkspace
        : "__custom__";
    }
    return workspaces[0]?.path ?? "";
  });
  const [customWorkspace, setCustomWorkspace] = useState(() =>
    initialWorkspace && !workspaces.some((ws) => ws.path === initialWorkspace)
      ? initialWorkspace
      : "",
  );
  const [agent, setAgent] = useState<SwarmAgent>("codex");
  const [useSource, setUseSource] = useState(false);
  const [accountId, setAccountId] = useState<string | undefined>(() =>
    defaultSessionLaunchAccountId(independentAccounts, "codex"),
  );
  const [model, setModel] = useState<string | undefined>(undefined);
  const [customModel, setCustomModel] = useState("");
  const [effort, setEffort] = useState<string | undefined>(undefined);
  const [selection, setSelection] = useState<SourceSelection | undefined>(undefined);
  const [initialPrompt, setInitialPrompt] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | undefined>(undefined);

  const sourceState = useModelSources(open && useSource);
  const sourceAgent = toSourceAgent(agent);
  const launchAccounts = useMemo(
    () => sessionLaunchAccounts(independentAccounts, agent),
    [agent, independentAccounts],
  );

  const prevOpenRef = useRef(false);
  useEffect(() => {
    const justOpened = open && !prevOpenRef.current;
    prevOpenRef.current = open;
    if (!open) return;
    setError(undefined);
    if (justOpened && initialWorkspace) {
      if (workspaces.some((ws) => ws.path === initialWorkspace)) {
        setWorkspace(initialWorkspace);
      } else {
        setWorkspace("__custom__");
        setCustomWorkspace(initialWorkspace);
      }
      return;
    }
    if (!workspace && workspaces[0]?.path) {
      setWorkspace(workspaces[0].path);
    }
  }, [initialWorkspace, open, workspace, workspaces]);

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
      setModel((current) => resolved.model ?? current);
      if (resolved.model) setEffort(resolved.effort);
    },
  });

  const choice = selectedSourceRoute(sourceState.sources, selection, sourceAgent);
  const effectiveWorkspace = (workspace === "__custom__" ? customWorkspace : workspace).trim();
  const effectiveModel = customModel.trim() || model;

  const canSubmit = Boolean(
    !busy &&
      goal.trim() &&
      effectiveWorkspace &&
      (!useSource || Boolean(choice)),
  );

  const submit = async (): Promise<void> => {
    if (!canSubmit) return;
    setBusy(true);
    setError(undefined);
    try {
      await onCreateSwarm({
        kind: "create",
        mode,
        ...(title.trim() ? { title: title.trim() } : {}),
        goal: goal.trim(),
        workspace: effectiveWorkspace,
        agent: useSource ? sourceAgent : agent,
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
        ...(mode === "collaborative"
          ? {
              monitorEnabled,
              ...(initialPrompt.trim() ? { initialPrompt: initialPrompt.trim() } : {}),
            }
          : {
              ...(origin.trim() ? { origin: origin.trim() } : {}),
              ...(initialHint.trim() ? { initialHints: [initialHint.trim()] } : {}),
              blackboardConfig: {
                bootstrapEnabled,
                maxConcurrency,
                ...(exploreAgent ? { exploreAgent } : {}),
                ...(exploreModel.trim() ? { exploreModel: exploreModel.trim() } : {}),
              },
            }),
      });
      setTitle("");
      setGoal("");
      setOrigin("");
      setInitialHint("");
      setInitialPrompt("");
      onOpenChange(false);
    } catch (err) {
      setError(displayError(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={(next) => { if (!busy) onOpenChange(next); }}>
      <DialogContent className="sm:max-w-xl" data-testid="new-swarm-dialog">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <Boxes className="size-4 text-primary" />
            {t("新建 Swarm 协同编队", "Create New Swarm")}
          </DialogTitle>
          <DialogDescription>
            {t(
              "创建一个由 Coordinator 主导的多 Agent 协同工作台，通过共享留言板与隔离工作树并行推进目标。",
              "Start a multi-agent swarm led by a Coordinator with a shared message board and optional isolated worktrees.",
            )}
          </DialogDescription>
        </DialogHeader>

        <div className="grid gap-3.5 py-1">
          <Field>
            <FieldLabel>{t("协同模式", "Swarm Mode")}</FieldLabel>
            <div className="grid grid-cols-2 gap-2">
              <button
                type="button"
                data-testid="swarm-mode-collaborative"
                aria-pressed={mode === "collaborative"}
                disabled={busy}
                onClick={() => setMode("collaborative")}
                className={`rounded-lg border px-3 py-2 text-left text-xs transition-colors ${
                  mode === "collaborative"
                    ? "border-primary bg-primary/10 text-foreground"
                    : "border-border bg-muted/20 text-muted-foreground hover:text-foreground"
                }`}
              >
                <div className="font-semibold">
                  {t("协同编队（AGY Swarm）", "Collaborative (Swarm)")}
                </div>
                <div className="mt-0.5 text-[11px] opacity-80">
                  {t(
                    "Coordinator + Workers 共享留言板、频道与工作树",
                    "Coordinator + Workers with board channels and worktrees",
                  )}
                </div>
              </button>
              <button
                type="button"
                data-testid="swarm-mode-blackboard"
                aria-pressed={mode === "blackboard"}
                disabled={busy}
                onClick={() => setMode("blackboard")}
                className={`rounded-lg border px-3 py-2 text-left text-xs transition-colors ${
                  mode === "blackboard"
                    ? "border-primary bg-primary/10 text-foreground"
                    : "border-border bg-muted/20 text-muted-foreground hover:text-foreground"
                }`}
              >
                <div className="font-semibold">
                  {t("黑板探索（Cairn Graph）", "Blackboard (Cairn)")}
                </div>
                <div className="mt-0.5 text-[11px] opacity-80">
                  {t(
                    "Fact-Intent-Hint 有向无环图，Reason/Explore 自动迭代",
                    "Directed Fact-Intent-Hint graph with Reason/Explore OODA loop",
                  )}
                </div>
              </button>
            </div>
          </Field>

          <Field>
            <FieldLabel htmlFor="new-swarm-goal">{t("Swarm 目标", "Goal")}</FieldLabel>
            <Textarea
              id="new-swarm-goal"
              rows={3}
              value={goal}
              onChange={(e) => setGoal(e.target.value)}
              placeholder={t(
                "描述这个 Swarm 要完成的目标、交付标准与约束…",
                "Describe the overall goal, deliverables, and constraints…",
              )}
              disabled={busy}
            />
          </Field>

          {mode === "blackboard" && (
            <div className="grid gap-3">
              <Field>
                <FieldLabel htmlFor="new-swarm-origin">
                  {t("Origin 起点/基线描述（可选）", "Origin / Starting Context (optional)")}
                </FieldLabel>
                <Textarea
                  id="new-swarm-origin"
                  rows={2}
                  value={origin}
                  onChange={(e) => setOrigin(e.target.value)}
                  placeholder={t(
                    "已知上下文、现状基线或初始假设（f001）…",
                    "Known baseline context or initial observation (f001)…",
                  )}
                  disabled={busy}
                />
              </Field>
              <Field>
                <FieldLabel htmlFor="new-swarm-hint">
                  {t("初始引导 Hint（可选）", "Initial Steering Hint (optional)")}
                </FieldLabel>
                <Input
                  id="new-swarm-hint"
                  value={initialHint}
                  onChange={(e) => setInitialHint(e.target.value)}
                  placeholder={t(
                    "例如：优先检查 apps/daemon-rs 与单测覆盖…",
                    "e.g. Prioritize auditing error paths before refactoring…",
                  )}
                  disabled={busy}
                />
              </Field>
            </div>
          )}

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
            <Field>
              <FieldLabel htmlFor="new-swarm-title">{t("标题（可选）", "Title (optional)")}</FieldLabel>
              <Input
                id="new-swarm-title"
                value={title}
                onChange={(e) => setTitle(e.target.value)}
                placeholder={t("留空则根据目标自动命名", "Auto-derived from goal if blank")}
                disabled={busy}
              />
            </Field>

            <Field>
              <FieldLabel htmlFor="new-swarm-workspace">{t("目标工作区", "Workspace")}</FieldLabel>
              <NativeSelect
                id="new-swarm-workspace"
                value={workspace}
                onChange={(e) => setWorkspace(e.target.value)}
                disabled={busy}
              >
                {workspaces.map((ws) => (
                  <NativeSelectOption key={ws.path} value={ws.path}>
                    {ws.label} ({ws.detail})
                  </NativeSelectOption>
                ))}
                <NativeSelectOption value="__custom__">
                  {t("自定义目录路径…", "Custom workspace path…")}
                </NativeSelectOption>
              </NativeSelect>
            </Field>
          </div>

          {(workspace === "__custom__" || workspaces.length === 0) && (
            <Field>
              <FieldLabel htmlFor="new-swarm-custom-ws">
                {t("工作区绝对路径", "Workspace path")}
              </FieldLabel>
              <Input
                id="new-swarm-custom-ws"
                value={workspace === "__custom__" ? customWorkspace : workspace}
                onChange={(e) => {
                  if (workspace === "__custom__") setCustomWorkspace(e.target.value);
                  else setWorkspace(e.target.value);
                }}
                placeholder="/Users/.../my-repo"
                disabled={busy}
              />
            </Field>
          )}

          <div className="grid gap-3 rounded-xl border border-border bg-muted/30 p-3">
            <div className="flex flex-wrap items-center justify-between gap-2">
              <span className="text-xs font-semibold">
                {mode === "blackboard"
                  ? t("Reason 模型配置", "Reason Runtime")
                  : t("Coordinator 运行配置", "Coordinator Runtime")}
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

            {mode === "blackboard" && (
            <div className="grid gap-3">
              <Field>
                <FieldLabel htmlFor="new-swarm-origin">
                  {t("Origin 起点/基线描述（可选）", "Origin / Starting Context (optional)")}
                </FieldLabel>
                <Textarea
                  id="new-swarm-origin"
                  rows={2}
                  value={origin}
                  onChange={(e) => setOrigin(e.target.value)}
                  placeholder={t(
                    "已知上下文、现状基线或初始假设（f001）…",
                    "Known baseline context or initial observation (f001)…",
                  )}
                  disabled={busy}
                />
              </Field>
              <Field>
                <FieldLabel htmlFor="new-swarm-hint">
                  {t("初始引导 Hint（可选）", "Initial Steering Hint (optional)")}
                </FieldLabel>
                <Input
                  id="new-swarm-hint"
                  value={initialHint}
                  onChange={(e) => setInitialHint(e.target.value)}
                  placeholder={t(
                    "例如：优先检查 apps/daemon-rs 与单测覆盖…",
                    "e.g. Prioritize auditing error paths before refactoring…",
                  )}
                  disabled={busy}
                />
              </Field>
            </div>
          )}

          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <Field>
                <FieldLabel htmlFor="new-swarm-agent">Agent</FieldLabel>
                <NativeSelect
                  id="new-swarm-agent"
                  value={agent}
                  onChange={(e) => {
                    const next = e.target.value as SwarmAgent;
                    setAgent(next);
                    setModel(undefined);
                    setEffort(undefined);
                  }}
                  disabled={busy}
                >
                  {SWARM_AGENTS.map((item) => (
                    <NativeSelectOption key={item.id} value={item.id}>
                      {item.label}
                    </NativeSelectOption>
                  ))}
                </NativeSelect>
              </Field>

              {!useSource && launchAccounts.length > 0 && (
                <Field>
                  <FieldLabel htmlFor="new-swarm-account">{t("账号", "Account")}</FieldLabel>
                  <NativeSelect
                    id="new-swarm-account"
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

          {mode === "collaborative" ? (
            <div className="grid gap-3">
              <div className="flex items-center justify-between rounded-lg border border-border bg-muted/20 px-3 py-2 text-xs">
                <div>
                  <div className="font-medium">
                    {t("自动停滞监控", "Auto Stall Monitor")}
                  </div>
                  <div className="text-[11px] text-muted-foreground">
                    {t(
                      "零 Token 巡检未回复 @mention、静默汇报或全员挂起并温和提醒",
                      "Zero-token check for unanswered mentions or idle stalls",
                    )}
                  </div>
                </div>
                <Switch
                  aria-label={t("自动停滞监控", "Auto Stall Monitor")}
                  checked={monitorEnabled}
                  onCheckedChange={setMonitorEnabled}
                  disabled={busy}
                />
              </div>

              <Field>
                <FieldLabel htmlFor="new-swarm-initial-prompt">
                  {t("Coordinator 初始指令（可选）", "Initial Coordinator Prompt (optional)")}
                </FieldLabel>
                <FieldDescription>
                  {t(
                    "留空将使用默认引导词，让 Coordinator 自动分析任务并编排 Workers。",
                    "Leave blank to let the coordinator automatically plan and recruit workers.",
                  )}
                </FieldDescription>
                <Textarea
                  id="new-swarm-initial-prompt"
                  rows={2}
                  value={initialPrompt}
                  onChange={(e) => setInitialPrompt(e.target.value)}
                  placeholder={t("补充额外要求、分工偏好或禁止事项…", "Extra instructions or constraints…")}
                  disabled={busy}
                />
              </Field>
            </div>
          ) : (
            <div className="grid gap-3 rounded-xl border border-border bg-muted/20 p-3">
              <div className="flex items-center justify-between text-xs">
                <span className="font-semibold">
                  {t("Explore 调度配置", "Explore Dispatch Config")}
                </span>
                <label className="flex items-center gap-2 text-muted-foreground">
                  <Switch
                    aria-label={t("自动 Bootstrap 探索", "Auto Bootstrap")}
                    checked={bootstrapEnabled}
                    onCheckedChange={setBootstrapEnabled}
                    disabled={busy}
                  />
                  <span>{t("自动 Bootstrap", "Bootstrap")}</span>
                </label>
              </div>
              <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
                <Field>
                  <FieldLabel htmlFor="new-swarm-concurrency">
                    {t("并发 Explore 数", "Max Concurrency")}
                  </FieldLabel>
                  <NativeSelect
                    id="new-swarm-concurrency"
                    value={String(maxConcurrency)}
                    onChange={(e) => setMaxConcurrency(Number(e.target.value) || 3)}
                    disabled={busy}
                  >
                    {[1, 2, 3, 4, 5, 6].map((n) => (
                      <NativeSelectOption key={n} value={String(n)}>
                        {n}
                      </NativeSelectOption>
                    ))}
                  </NativeSelect>
                </Field>
                <Field>
                  <FieldLabel htmlFor="new-swarm-explore-agent">
                    {t("Explore Agent（可选）", "Explore Agent")}
                  </FieldLabel>
                  <NativeSelect
                    id="new-swarm-explore-agent"
                    value={exploreAgent}
                    onChange={(e) => setExploreAgent(e.target.value)}
                    disabled={busy}
                  >
                    <NativeSelectOption value="">
                      {t("同 Reason", "Same as Reason")}
                    </NativeSelectOption>
                    {SWARM_AGENTS.map((item) => (
                      <NativeSelectOption key={item.id} value={item.id}>
                        {item.label}
                      </NativeSelectOption>
                    ))}
                  </NativeSelect>
                </Field>
                <Field>
                  <FieldLabel htmlFor="new-swarm-explore-model">
                    {t("Explore 模型（可选）", "Explore Model")}
                  </FieldLabel>
                  <Input
                    id="new-swarm-explore-model"
                    value={exploreModel}
                    onChange={(e) => setExploreModel(e.target.value)}
                    placeholder={t("默认跟随 Reason", "Inherit Reason model")}
                    disabled={busy}
                  />
                </Field>
              </div>
            </div>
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
          <Button disabled={!canSubmit} onClick={() => void submit()}>
            {busy && <Spinner data-icon="inline-start" />}
            {t("启动 Swarm", "Launch Swarm")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
