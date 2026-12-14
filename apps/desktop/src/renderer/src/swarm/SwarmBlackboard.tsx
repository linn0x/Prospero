import { useMemo, useState } from "react";
import {
  Brain,
  CheckCircle2,
  ExternalLink,
  GitBranch,
  Lightbulb,
  ListTree,
  Pause,
  Play,
  Plus,
  Send,
  Sparkles,
  X,
  XCircle,
} from "lucide-react";
import type {
  SwarmAction,
  SwarmBlackboard as SwarmBlackboardData,
  SwarmDetail,
  SwarmFact,
  SwarmIntent,
  SwarmIntentStatus,
} from "../../../shared/types";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { useLocale } from "../locale";

type SelectedNode =
  | { type: "fact"; fact: SwarmFact }
  | { type: "intent"; intent: SwarmIntent }
  | null;

type LayoutNode =
  | {
      key: string;
      kind: "fact";
      fact: SwarmFact;
      col: number;
      row: number;
      x: number;
      y: number;
    }
  | {
      key: string;
      kind: "intent";
      intent: SwarmIntent;
      col: number;
      row: number;
      x: number;
      y: number;
    };

type LayoutEdge = {
  id: string;
  x1: number;
  y1: number;
  x2: number;
  y2: number;
  status: "active" | "concluded" | "abandoned" | "failed";
};

function intentStatusLabel(
  status: SwarmIntentStatus,
  t: (zh: string, en: string) => string,
): string {
  switch (status) {
    case "open":
      return t("待探索", "Open");
    case "running":
      return t("探索中", "Running");
    case "concluded":
      return t("已收敛", "Concluded");
    case "abandoned":
      return t("已放弃", "Abandoned");
    case "failed":
      return t("失败", "Failed");
  }
}

function truncateLabel(text: string, limit: number): string {
  const clean = text.replace(/\s+/g, " ").trim();
  if (clean.length <= limit) return clean;
  return `${clean.slice(0, Math.max(1, limit - 1))}…`;
}

function computeDagLayout(bb: SwarmBlackboardData): {
  nodes: LayoutNode[];
  edges: LayoutEdge[];
  width: number;
  height: number;
} {
  const factDepth = new Map<string, number>();
  const intentDepth = new Map<string, number>();
  const producerByFact = new Map<string, SwarmIntent>();

  for (const intent of bb.intents) {
    if (intent.toFactId) {
      producerByFact.set(intent.toFactId, intent);
    }
  }

  for (const fact of bb.facts) {
    factDepth.set(fact.id, 0);
  }

  // Relax topological depths across Fact -> Intent -> Fact edges.
  const maxPasses = Math.max(2, bb.facts.length + bb.intents.length + 1);
  for (let pass = 0; pass < maxPasses; pass++) {
    let changed = false;
    for (const intent of bb.intents) {
      const parentDepths = intent.from.map((fid) => factDepth.get(fid) ?? 0);
      const nextDepth = (parentDepths.length > 0 ? Math.max(...parentDepths) : 0) + 1;
      if ((intentDepth.get(intent.id) ?? -1) < nextDepth) {
        intentDepth.set(intent.id, nextDepth);
        changed = true;
      }
      if (intent.toFactId) {
        const factCol = nextDepth + 1;
        if ((factDepth.get(intent.toFactId) ?? 0) < factCol) {
          factDepth.set(intent.toFactId, factCol);
          changed = true;
        }
      }
    }
    if (!changed) break;
  }

  const colBuckets = new Map<number, Array<{ kind: "fact"; fact: SwarmFact } | { kind: "intent"; intent: SwarmIntent }>>();
  for (const fact of bb.facts) {
    const col = factDepth.get(fact.id) ?? (producerByFact.has(fact.id) ? 2 : 0);
    const bucket = colBuckets.get(col) ?? [];
    bucket.push({ kind: "fact", fact });
    colBuckets.set(col, bucket);
  }
  for (const intent of bb.intents) {
    const col = intentDepth.get(intent.id) ?? 1;
    const bucket = colBuckets.get(col) ?? [];
    bucket.push({ kind: "intent", intent });
    colBuckets.set(col, bucket);
  }

  const nodeW = 196;
  const nodeH = 68;
  const colGap = 56;
  const rowGap = 20;
  const padX = 20;
  const padY = 20;

  const sortedCols = [...colBuckets.keys()].sort((a, b) => a - b);
  const maxRows = Math.max(
    1,
    ...sortedCols.map((col) => colBuckets.get(col)?.length ?? 0),
  );

  const nodes: LayoutNode[] = [];
  const byKey = new Map<string, LayoutNode>();

  for (const col of sortedCols) {
    const bucket = colBuckets.get(col) ?? [];
    const colHeight = bucket.length * nodeH + Math.max(0, bucket.length - 1) * rowGap;
    const totalHeight = maxRows * nodeH + Math.max(0, maxRows - 1) * rowGap;
    const offsetY = padY + (totalHeight - colHeight) / 2;

    bucket.forEach((entry, row) => {
      const x = padX + sortedCols.indexOf(col) * (nodeW + colGap);
      const y = offsetY + row * (nodeH + rowGap);
      if (entry.kind === "fact") {
        const node: LayoutNode = {
          key: `fact:${entry.fact.id}`,
          kind: "fact",
          fact: entry.fact,
          col,
          row,
          x,
          y,
        };
        nodes.push(node);
        byKey.set(node.key, node);
      } else {
        const node: LayoutNode = {
          key: `intent:${entry.intent.id}`,
          kind: "intent",
          intent: entry.intent,
          col,
          row,
          x,
          y,
        };
        nodes.push(node);
        byKey.set(node.key, node);
      }
    });
  }

  const edges: LayoutEdge[] = [];
  for (const intent of bb.intents) {
    const target = byKey.get(`intent:${intent.id}`);
    if (!target) continue;
    const edgeStatus: LayoutEdge["status"] =
      intent.status === "concluded"
        ? "concluded"
        : intent.status === "abandoned"
          ? "abandoned"
          : intent.status === "failed"
            ? "failed"
            : "active";
    for (const fid of intent.from) {
      const src = byKey.get(`fact:${fid}`);
      if (!src) continue;
      edges.push({
        id: `${fid}->${intent.id}`,
        x1: src.x + nodeW,
        y1: src.y + nodeH / 2,
        x2: target.x,
        y2: target.y + nodeH / 2,
        status: edgeStatus,
      });
    }
    if (intent.toFactId) {
      const outFact = byKey.get(`fact:${intent.toFactId}`);
      if (outFact) {
        edges.push({
          id: `${intent.id}->${intent.toFactId}`,
          x1: target.x + nodeW,
          y1: target.y + nodeH / 2,
          x2: outFact.x,
          y2: outFact.y + nodeH / 2,
          status: edgeStatus,
        });
      }
    }
  }

  const width = Math.max(
    420,
    padX * 2 + sortedCols.length * nodeW + Math.max(0, sortedCols.length - 1) * colGap,
  );
  const height = Math.max(
    220,
    padY * 2 + maxRows * nodeH + Math.max(0, maxRows - 1) * rowGap,
  );

  return { nodes, edges, width, height };
}

/** Interactive Cairn-style Fact-Intent-Hint Blackboard workbench for Swarm explore/reason mode. */
export function SwarmBlackboard({
  detail,
  compact = false,
  onAction,
  onOpenSession,
}: {
  detail: SwarmDetail;
  compact?: boolean | undefined;
  onAction: (action: SwarmAction) => Promise<void>;
  onOpenSession?: ((sessionId: string) => void) | undefined;
}) {
  const { t } = useLocale();
  const bb = detail.blackboard;
  const [viewMode, setViewMode] = useState<"graph" | "list">(compact ? "list" : "graph");
  const [selected, setSelected] = useState<SelectedNode>(null);
  const [hintDraft, setHintDraft] = useState("");
  const [concludeDraft, setConcludeDraft] = useState("");
  const [newIntentDraft, setNewIntentDraft] = useState("");
  const [completeOpen, setCompleteOpen] = useState(false);
  const [completeSummary, setCompleteSummary] = useState("");
  const [busyKey, setBusyKey] = useState<string | null>(null);

  const layout = useMemo(() => (bb ? computeDagLayout(bb) : null), [bb]);

  if (!bb) {
    return (
      <div className="swarm-bb-empty" data-testid="swarm-bb-empty">
        <Brain className="size-5 text-muted-foreground" />
        <p>{t("黑板数据尚未初始化", "Blackboard graph is not initialized yet.")}</p>
      </div>
    );
  }

  const openIntents = bb.intents.filter((i) => i.status === "open").length;
  const runningIntents = bb.intents.filter((i) => i.status === "running").length;
  const concludedIntents = bb.intents.filter((i) => i.status === "concluded").length;
  const isArchived = detail.swarm.status === "archived";
  const isCompleted = detail.swarm.status === "completed";
  const isPaused = bb.config.paused;

  const runOp = async (key: string, action: SwarmAction, after?: () => void) => {
    setBusyKey(key);
    try {
      await onAction(action);
      after?.();
    } finally {
      setBusyKey(null);
    }
  };

  const submitHint = async () => {
    const content = hintDraft.trim();
    if (!content || busyKey) return;
    await runOp(
      "hint",
      { kind: "blackboard_hint", swarmId: detail.swarm.id, content, creator: "user" },
      () => setHintDraft(""),
    );
  };

  const activeNode =
    selected?.type === "fact"
      ? bb.facts.find((f) => f.id === selected.fact.id)
        ? { type: "fact" as const, fact: bb.facts.find((f) => f.id === selected.fact.id)! }
        : null
      : selected?.type === "intent"
        ? bb.intents.find((i) => i.id === selected.intent.id)
          ? { type: "intent" as const, intent: bb.intents.find((i) => i.id === selected.intent.id)! }
          : null
        : null;

  return (
    <div className="swarm-bb-shell" data-compact={compact ? "true" : "false"} data-testid="swarm-blackboard">
      <div className="swarm-bb-toolbar">
        <div className="swarm-bb-metrics">
          <Badge variant={isCompleted ? "secondary" : "outline"} className="h-5 text-[10.5px]">
            {isCompleted
              ? t("已完成", "Completed")
              : isPaused
                ? t("已暂停", "Paused")
                : bb.activeReason
                  ? t("Reason 规划中", "Reasoning")
                  : t("探索运行中", "Active")}
          </Badge>
          <span className="swarm-bb-stat" data-testid="bb-stat-facts">
            {bb.facts.length} {t("Facts", "Facts")}
          </span>
          <span className="swarm-bb-stat" data-testid="bb-stat-intents">
            {openIntents} {t("待办", "Open")} · {runningIntents} {t("运行", "Run")} · {concludedIntents}{" "}
            {t("收敛", "Done")}
          </span>
          <span className="swarm-bb-stat" data-testid="bb-stat-hints">
            {bb.hints.length} {t("Hints", "Hints")}
          </span>
        </div>

        <div className="swarm-bb-controls">
          <div className="swarm-bb-view-switch" role="group" aria-label={t("黑板视图模式", "Blackboard view")}>
            <button
              type="button"
              data-testid="bb-view-graph"
              data-active={viewMode === "graph" ? "true" : "false"}
              className="swarm-bb-view-btn"
              onClick={() => setViewMode("graph")}
            >
              <GitBranch className="size-3" />
              <span>{t("图谱", "Graph")}</span>
            </button>
            <button
              type="button"
              data-testid="bb-view-list"
              data-active={viewMode === "list" ? "true" : "false"}
              className="swarm-bb-view-btn"
              onClick={() => setViewMode("list")}
            >
              <ListTree className="size-3" />
              <span>{t("列表", "List")}</span>
            </button>
          </div>

          {!isArchived && !isCompleted && (
            <>
              <Button
                size="xs"
                variant="outline"
                disabled={Boolean(busyKey)}
                data-testid="bb-pause-btn"
                onClick={() =>
                  void runOp("pause", {
                    kind: "blackboard_control",
                    swarmId: detail.swarm.id,
                    op: isPaused ? "resume" : "pause",
                  })
                }
              >
                {isPaused ? (
                  <>
                    <Play data-icon="inline-start" />
                    {t("继续", "Resume")}
                  </>
                ) : (
                  <>
                    <Pause data-icon="inline-start" />
                    {t("暂停", "Pause")}
                  </>
                )}
              </Button>
              <Button
                size="xs"
                variant="outline"
                disabled={Boolean(busyKey) || Boolean(bb.activeReason)}
                data-testid="bb-reason-btn"
                onClick={() =>
                  void runOp("reason", {
                    kind: "blackboard_control",
                    swarmId: detail.swarm.id,
                    op: "trigger_reason",
                  })
                }
              >
                <Sparkles data-icon="inline-start" />
                {t("Reason", "Reason")}
              </Button>
              <Button
                size="xs"
                variant="secondary"
                disabled={Boolean(busyKey)}
                data-testid="bb-complete-toggle"
                onClick={() => setCompleteOpen((prev) => !prev)}
              >
                <CheckCircle2 data-icon="inline-start" />
                {t("完成收尾", "Complete")}
              </Button>
            </>
          )}
        </div>
      </div>

      <div className="swarm-bb-goal-strip">
        <div>
          <span className="swarm-bb-strip-label">{t("Goal", "Goal")}:</span>{" "}
          <span>{bb.goal}</span>
        </div>
        {bb.config.exploreModel && (
          <span className="swarm-bb-strip-meta">
            Explore: {bb.config.exploreAgent ?? "default"} / {bb.config.exploreModel} · max{" "}
            {bb.config.maxConcurrency}
          </span>
        )}
      </div>

      {completeOpen && (
        <div className="swarm-bb-complete-box" data-testid="bb-complete-form">
          <div className="flex items-center justify-between text-xs font-semibold">
            <span>{t("手动完成黑板并写入结论", "Complete Blackboard Search")}</span>
            <button type="button" onClick={() => setCompleteOpen(false)} aria-label={t("关闭", "Close")}>
              <X className="size-3.5" />
            </button>
          </div>
          <Textarea
            rows={2}
            value={completeSummary}
            onChange={(e) => setCompleteSummary(e.target.value)}
            placeholder={t("输入最终结论与验证摘要…", "Enter final synthesis grounded in current facts…")}
          />
          <div className="flex justify-end gap-2">
            <Button size="xs" variant="ghost" onClick={() => setCompleteOpen(false)}>
              {t("取消", "Cancel")}
            </Button>
            <Button
              size="xs"
              disabled={!completeSummary.trim() || Boolean(busyKey)}
              data-testid="bb-complete-submit"
              onClick={() =>
                void runOp(
                  "complete",
                  {
                    kind: "blackboard_complete",
                    swarmId: detail.swarm.id,
                    fromFacts: bb.facts.map((f) => f.id),
                    description: completeSummary.trim(),
                    creator: "user",
                  },
                  () => {
                    setCompleteSummary("");
                    setCompleteOpen(false);
                  },
                )
              }
            >
              {t("确认完成", "Mark Complete")}
            </Button>
          </div>
        </div>
      )}

      <div className="swarm-bb-workspace">
        <div className="swarm-bb-main">
          {viewMode === "graph" && layout ? (
            <div className="swarm-bb-graph-scroll" data-testid="bb-graph-view">
              <svg
                className="swarm-bb-svg"
                width={layout.width}
                height={layout.height}
                viewBox={`0 0 ${layout.width} ${layout.height}`}
              >
                <defs>
                  <marker
                    id="swarm-bb-arrow"
                    viewBox="0 0 10 10"
                    refX="8"
                    refY="5"
                    markerWidth="6"
                    markerHeight="6"
                    orient="auto-start-reverse"
                  >
                    <path d="M 0 1 L 10 5 L 0 9 z" className="swarm-bb-arrow-head" />
                  </marker>
                </defs>

                {layout.edges.map((edge) => {
                  const mx = (edge.x1 + edge.x2) / 2;
                  const d = `M ${edge.x1} ${edge.y1} C ${mx} ${edge.y1}, ${mx} ${edge.y2}, ${edge.x2} ${edge.y2}`;
                  return (
                    <path
                      key={edge.id}
                      d={d}
                      fill="none"
                      className="swarm-bb-edge"
                      data-status={edge.status}
                      markerEnd="url(#swarm-bb-arrow)"
                    />
                  );
                })}

                {layout.nodes.map((node) => {
                  const isSelected =
                    (node.kind === "fact" &&
                      activeNode?.type === "fact" &&
                      activeNode.fact.id === node.fact.id) ||
                    (node.kind === "intent" &&
                      activeNode?.type === "intent" &&
                      activeNode.intent.id === node.intent.id);

                  if (node.kind === "fact") {
                    const isOrigin = node.fact.id === "f001";
                    return (
                      <g
                        key={node.key}
                        transform={`translate(${node.x}, ${node.y})`}
                        className="swarm-bb-node"
                        data-kind="fact"
                        data-origin={isOrigin ? "true" : "false"}
                        data-selected={isSelected ? "true" : "false"}
                        data-testid={`bb-node-${node.fact.id}`}
                        onClick={() => setSelected({ type: "fact", fact: node.fact })}
                      >
                        <rect width={196} height={68} rx={10} ry={10} />
                        <text x={12} y={20} className="swarm-bb-node-id">
                          {isOrigin ? `${node.fact.id} · Origin` : `${node.fact.id} · Fact`}
                        </text>
                        <text x={12} y={40} className="swarm-bb-node-title">
                          {truncateLabel(node.fact.description, 26)}
                        </text>
                        <text x={12} y={56} className="swarm-bb-node-meta">
                          {truncateLabel(node.fact.creator, 22)}
                        </text>
                      </g>
                    );
                  }

                  return (
                    <g
                      key={node.key}
                      transform={`translate(${node.x}, ${node.y})`}
                      className="swarm-bb-node"
                      data-kind="intent"
                      data-status={node.intent.status}
                      data-selected={isSelected ? "true" : "false"}
                      data-testid={`bb-node-${node.intent.id}`}
                      onClick={() => setSelected({ type: "intent", intent: node.intent })}
                    >
                      <rect width={196} height={68} rx={10} ry={10} />
                      <text x={12} y={20} className="swarm-bb-node-id">
                        {node.intent.id} · {intentStatusLabel(node.intent.status, t)}
                      </text>
                      <text x={12} y={40} className="swarm-bb-node-title">
                        {truncateLabel(node.intent.description, 26)}
                      </text>
                      <text x={12} y={56} className="swarm-bb-node-meta">
                        {node.intent.workerName ? `@${node.intent.workerName}` : node.intent.kind}
                      </text>
                    </g>
                  );
                })}
              </svg>
            </div>
          ) : (
            <div className="swarm-bb-list-scroll" data-testid="bb-list-view">
              <section className="swarm-bb-section">
                <h4 className="swarm-bb-section-title">
                  {t("Intents（待办与进行中分支）", "Intents")}
                </h4>
                <div className="swarm-bb-card-grid">
                  {bb.intents.map((intent) => (
                    <button
                      key={intent.id}
                      type="button"
                      className="swarm-bb-item-card"
                      data-status={intent.status}
                      data-selected={
                        activeNode?.type === "intent" && activeNode.intent.id === intent.id
                          ? "true"
                          : "false"
                      }
                      data-testid={`bb-list-intent-${intent.id}`}
                      onClick={() => setSelected({ type: "intent", intent })}
                    >
                      <div className="swarm-bb-item-head">
                        <span className="font-mono text-[11px] font-semibold">{intent.id}</span>
                        <Badge variant="outline" className="h-4 px-1 text-[10px]">
                          {intentStatusLabel(intent.status, t)}
                        </Badge>
                      </div>
                      <p className="swarm-bb-item-desc">{intent.description}</p>
                      <div className="swarm-bb-item-foot">
                        <span>from: {intent.from.join(", ") || "—"}</span>
                        {intent.toFactId && <span>→ {intent.toFactId}</span>}
                      </div>
                    </button>
                  ))}
                </div>
              </section>

              <section className="swarm-bb-section">
                <h4 className="swarm-bb-section-title">{t("Facts（已验证事实）", "Facts")}</h4>
                <div className="swarm-bb-card-grid">
                  {bb.facts.map((fact) => (
                    <button
                      key={fact.id}
                      type="button"
                      className="swarm-bb-item-card"
                      data-kind="fact"
                      data-selected={
                        activeNode?.type === "fact" && activeNode.fact.id === fact.id
                          ? "true"
                          : "false"
                      }
                      data-testid={`bb-list-fact-${fact.id}`}
                      onClick={() => setSelected({ type: "fact", fact })}
                    >
                      <div className="swarm-bb-item-head">
                        <span className="font-mono text-[11px] font-semibold">{fact.id}</span>
                        <span className="text-[10.5px] text-muted-foreground">{fact.creator}</span>
                      </div>
                      <p className="swarm-bb-item-desc">{fact.description}</p>
                    </button>
                  ))}
                </div>
              </section>

              {bb.hints.length > 0 && (
                <section className="swarm-bb-section">
                  <h4 className="swarm-bb-section-title">
                    {t("用户引导 Hints", "Steering Hints")}
                  </h4>
                  <div className="grid gap-1.5">
                    {bb.hints.map((hint) => (
                      <div key={hint.id} className="swarm-bb-hint-chip" data-testid={`bb-hint-${hint.id}`}>
                        <Lightbulb className="size-3.5 shrink-0 text-amber-500" />
                        <span className="font-mono text-[10.5px] opacity-70">{hint.id}</span>
                        <span className="flex-1 text-xs">{hint.content}</span>
                      </div>
                    ))}
                  </div>
                </section>
              )}
            </div>
          )}
        </div>

        {activeNode && (
          <aside className="swarm-bb-inspector" data-testid="bb-node-inspector">
            <div className="swarm-bb-inspector-head">
              <div className="flex items-center gap-1.5">
                <span className="font-mono text-xs font-semibold">
                  {activeNode.type === "fact" ? activeNode.fact.id : activeNode.intent.id}
                </span>
                <Badge variant="outline" className="h-4 px-1 text-[10px]">
                  {activeNode.type === "fact"
                    ? "Fact"
                    : intentStatusLabel(activeNode.intent.status, t)}
                </Badge>
              </div>
              <Button
                size="icon-xs"
                variant="ghost"
                aria-label={t("关闭详情", "Close inspector")}
                onClick={() => setSelected(null)}
              >
                <X className="size-3.5" />
              </Button>
            </div>

            <div className="swarm-bb-inspector-body">
              <p className="text-xs leading-relaxed text-foreground">
                {activeNode.type === "fact"
                  ? activeNode.fact.description
                  : activeNode.intent.description}
              </p>

              {activeNode.type === "intent" ? (
                <div className="grid gap-2.5 pt-1">
                  <div className="text-[11px] text-muted-foreground">
                    from: {activeNode.intent.from.join(", ") || "—"}
                    {activeNode.intent.toFactId ? ` · produced: ${activeNode.intent.toFactId}` : ""}
                  </div>

                  {activeNode.intent.sessionId && onOpenSession && (
                    <Button
                      size="xs"
                      variant="secondary"
                      data-testid="bb-open-session-btn"
                      onClick={() => onOpenSession(activeNode.intent.sessionId!)}
                    >
                      <ExternalLink data-icon="inline-start" />
                      {t("打开探索会话", "Open Session")}
                    </Button>
                  )}

                  {!isArchived &&
                    (activeNode.intent.status === "open" ||
                      activeNode.intent.status === "running") && (
                      <div className="grid gap-2 rounded-lg border border-border bg-muted/20 p-2">
                        <Input
                          value={concludeDraft}
                          onChange={(e) => setConcludeDraft(e.target.value)}
                          placeholder={t(
                            "输入结论可直接收敛为 Fact…",
                            "Conclusion text to record directly…",
                          )}
                          data-testid="bb-conclude-input"
                        />
                        <div className="flex flex-wrap gap-1.5">
                          <Button
                            size="xs"
                            variant="default"
                            disabled={!concludeDraft.trim() || Boolean(busyKey)}
                            data-testid="bb-conclude-btn"
                            onClick={() =>
                              void runOp(
                                "conclude",
                                {
                                  kind: "blackboard_conclude",
                                  swarmId: detail.swarm.id,
                                  intentId: activeNode.intent.id,
                                  description: concludeDraft.trim(),
                                  creator: "user",
                                },
                                () => setConcludeDraft(""),
                              )
                            }
                          >
                            <CheckCircle2 data-icon="inline-start" />
                            {t("直接收敛", "Conclude")}
                          </Button>
                          {activeNode.intent.status === "running" &&
                            activeNode.intent.sessionId && (
                              <Button
                                size="xs"
                                variant="outline"
                                disabled={Boolean(busyKey)}
                                data-testid="bb-steer-conclude-btn"
                                onClick={() =>
                                  void runOp("steer", {
                                    kind: "blackboard_conclude",
                                    swarmId: detail.swarm.id,
                                    intentId: activeNode.intent.id,
                                    forcePrompt: true,
                                    creator: "user",
                                  })
                                }
                              >
                                {t("要求会话立即收尾", "Steer to Conclude")}
                              </Button>
                            )}
                          <Button
                            size="xs"
                            variant="ghost"
                            className="text-destructive"
                            disabled={Boolean(busyKey)}
                            data-testid="bb-abandon-btn"
                            onClick={() =>
                              void runOp("abandon", {
                                kind: "blackboard_abandon",
                                swarmId: detail.swarm.id,
                                intentId: activeNode.intent.id,
                                reason: "Abandoned from Blackboard UI",
                              })
                            }
                          >
                            <XCircle data-icon="inline-start" />
                            {t("放弃", "Abandon")}
                          </Button>
                        </div>
                      </div>
                    )}
                </div>
              ) : (
                !isArchived &&
                !isCompleted && (
                  <div className="grid gap-2 rounded-lg border border-border bg-muted/20 p-2">
                    <div className="text-[11px] font-medium">
                      {t("从此 Fact 派生新 Intent", "Branch New Intent from Fact")}
                    </div>
                    <Input
                      value={newIntentDraft}
                      onChange={(e) => setNewIntentDraft(e.target.value)}
                      placeholder={t("输入探索方向…", "Describe explore intent…")}
                      data-testid="bb-branch-intent-input"
                    />
                    <Button
                      size="xs"
                      variant="secondary"
                      disabled={!newIntentDraft.trim() || Boolean(busyKey)}
                      data-testid="bb-branch-intent-btn"
                      onClick={() =>
                        void runOp(
                          "intent",
                          {
                            kind: "blackboard_intent",
                            swarmId: detail.swarm.id,
                            fromFacts: [activeNode.fact.id],
                            description: newIntentDraft.trim(),
                            creator: "user",
                          },
                          () => setNewIntentDraft(""),
                        )
                      }
                    >
                      <Plus data-icon="inline-start" />
                      {t("创建 Intent", "Create Intent")}
                    </Button>
                  </div>
                )
              )}
            </div>
          </aside>
        )}
      </div>

      {!isArchived && !isCompleted && (
        <div className="swarm-bb-hint-bar">
          <Lightbulb className="size-3.5 shrink-0 text-amber-500" />
          <Input
            value={hintDraft}
            onChange={(e) => setHintDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter" && !e.shiftKey) {
                e.preventDefault();
                void submitHint();
              }
            }}
            placeholder={t(
              "添加引导 Hint（会立即注入下一轮 Reason 与 running Explore）…",
              "Add a steering Hint (injected into Reason & Explore)…",
            )}
            data-testid="bb-hint-input"
          />
          <Button
            size="xs"
            disabled={!hintDraft.trim() || Boolean(busyKey)}
            data-testid="bb-hint-submit"
            onClick={() => void submitHint()}
          >
            <Send data-icon="inline-start" />
            {t("发送", "Send")}
          </Button>
        </div>
      )}
    </div>
  );
}
