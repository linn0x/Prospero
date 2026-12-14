export type SwarmStatus = "active" | "completed" | "archived";
export type SwarmMode = "collaborative" | "blackboard";
export type SwarmWakeMode = "mentions" | "anything";
export type SwarmIntentKind = "bootstrap" | "explore";
export type SwarmIntentStatus = "open" | "running" | "concluded" | "abandoned" | "failed";
export type SwarmReasonStatus = "running" | "completed" | "failed";
export type BlackboardControlOp = "pause" | "resume" | "trigger_reason" | "update_config";
export type SwarmMemberRole = "coordinator" | "worker";
export type SwarmMemberState = "working" | "waiting" | "stopped" | "killed";
export type SwarmWorkspaceMode = "inherit" | "share" | "branch";
export type SwarmPostKind = "post" | "brief" | "status" | "done" | "model_switch" | "system";
export type SwarmChannelOp = "create" | "list" | "subscribe" | "unsubscribe" | "archive";

export type BlackboardConfig = {
  bootstrapEnabled: boolean;
  maxIntentsPerReason: number;
  maxConcurrency: number;
  paused: boolean;
  reasonAgent?: string | null;
  reasonAccountId?: string | null;
  reasonModel?: string | null;
  reasonEffort?: string | null;
  exploreAgent?: string | null;
  exploreAccountId?: string | null;
  exploreModel?: string | null;
  exploreEffort?: string | null;
};

export type SwarmFact = {
  swarmId: string;
  id: string;
  description: string;
  creator: string;
  createdAt: number;
};

export type SwarmIntent = {
  swarmId: string;
  id: string;
  from: string[];
  toFactId?: string | null;
  description: string;
  kind: SwarmIntentKind;
  status: SwarmIntentStatus;
  creator: string;
  workerName?: string | null;
  sessionId?: string | null;
  createdAt: number;
  startedAt?: number | null;
  concludedAt?: number | null;
};

export type SwarmHint = {
  swarmId: string;
  id: string;
  content: string;
  creator: string;
  createdAt: number;
};

export type SwarmReasonRun = {
  swarmId: string;
  id: string;
  triggerReason: string;
  status: SwarmReasonStatus;
  sessionId?: string | null;
  summary?: string | null;
  createdAt: number;
  finishedAt?: number | null;
};

export type SwarmBlackboard = {
  origin: string;
  goal: string;
  config: BlackboardConfig;
  facts: SwarmFact[];
  intents: SwarmIntent[];
  hints: SwarmHint[];
  reasons: SwarmReasonRun[];
  activeReason?: SwarmReasonRun | null;
};

export type SwarmStallReport = {
  stalled: boolean;
  cause?: string | null;
  targetMember?: string | null;
  summary: string;
  alerted: boolean;
  alertSeq?: number | null;
};

export type SwarmOverviewThread = {
  id: string;
  title: string;
  goal: string;
  tasks: string[];
};

export type SwarmOverview = {
  goalTitle: string;
  goalLine: string;
  tasks: Record<string, string>;
  threads: SwarmOverviewThread[];
};

export type SwarmSummary = {
  id: string;
  title: string;
  goal: string;
  workspace: string;
  status: SwarmStatus;
  mode?: SwarmMode;
  monitorEnabled?: boolean;
  coordinatorSessionId: string;
  memberCount: number;
  workingCount: number;
  waitingCount: number;
  postCount: number;
  factCount?: number;
  openIntentCount?: number;
  runningIntentCount?: number;
  hintCount?: number;
  latestPostPreview?: string | null;
  createdAt: number;
  updatedAt: number;
};

export type SwarmMember = {
  swarmId: string;
  name: string;
  role: SwarmMemberRole;
  addedBy: string;
  groupName?: string | null;
  sessionId: string;
  agent: string;
  accountId?: string | null;
  model?: string | null;
  effort?: string | null;
  workspaceMode: SwarmWorkspaceMode;
  workspacePath: string;
  worktreeAssetId?: string | null;
  channels: string[];
  state: SwarmMemberState;
  wakeMode?: SwarmWakeMode;
  parkedSinceSeq?: number;
  lastSeenSeq: number;
  lastPostSeq?: number | null;
  lastPostAt?: number | null;
  pendingPermissions?: number | null;
  pendingQuestions?: number | null;
  createdAt: number;
  updatedAt: number;
  killedAt?: number | null;
};

export type SwarmChannel = {
  swarmId: string;
  name: string;
  topic: string;
  createdBy: string;
  archived: boolean;
  subscriberCount: number;
  createdAt: number;
};

export type SwarmScreenshot = {
  path: string;
  caption: string;
  author: string;
  seq: number;
  createdAt: number;
};

export type SwarmPostScreenshot = {
  path: string;
  caption: string;
};

export type SwarmPost = {
  swarmId: string;
  seq: number;
  channel: string;
  author: string;
  kind: SwarmPostKind;
  body: string;
  mentions: string[];
  screenshots: SwarmPostScreenshot[];
  createdAt: number;
};

export type SwarmDetail = {
  swarm: SwarmSummary;
  overview: SwarmOverview;
  channels: SwarmChannel[];
  members: SwarmMember[];
  posts: SwarmPost[];
  screenshots: SwarmScreenshot[];
  blackboard?: SwarmBlackboard | null;
};

export type SwarmModelEntry = {
  id: string;
  label?: string | null;
  description?: string | null;
  supportedEfforts?: string[];
  defaultEffort?: string | null;
  isDefault?: boolean;
};

export type SwarmAgentModelsInfo = {
  agent: string;
  accountId?: string | null;
  accountName?: string | null;
  available?: boolean;
  models: SwarmModelEntry[];
  currentModel?: string | null;
  currentEffort?: string | null;
};

export type SwarmModelsCatalog = {
  workspace?: string | null;
  agents?: SwarmAgentModelsInfo[];
  [key: string]: unknown;
};

export type SwarmActionError = {
  code: string;
  message: string;
};

export type SwarmAction =
  | { kind: "list" }
  | { kind: "get"; swarmId: string; sinceSeq?: number }
  | {
      kind: "create";
      title?: string;
      goal: string;
      workspace: string;
      agent: string;
      accountId?: string;
      model?: string;
      effort?: string;
      sourceId?: string;
      routeId?: string;
      revision?: number;
      initialPrompt?: string;
      mode?: SwarmMode;
      origin?: string;
      monitorEnabled?: boolean;
      blackboardConfig?: Partial<BlackboardConfig>;
      initialHints?: string[];
    }
  | { kind: "title"; swarmId: string; title: string; caller?: string }
  | { kind: "overview_set"; swarmId: string; overview: SwarmOverview; caller?: string }
  | {
      kind: "add";
      swarmId: string;
      name: string;
      brief: string;
      agent?: string;
      accountId?: string;
      model?: string;
      effort?: string;
      sourceId?: string;
      routeId?: string;
      revision?: number;
      workspace?: SwarmWorkspaceMode;
      fork?: string;
      n?: number;
      tasks?: string[];
      channels?: string[];
      addedBy?: string;
    }
  | { kind: "post"; swarmId: string; channel?: string; author?: string; text: string }
  | {
      kind: "read";
      swarmId: string;
      channel?: string;
      sinceSeq?: number;
      limit?: number;
      seqs?: number[];
      status?: boolean;
    }
  | {
      kind: "wait";
      swarmId: string;
      member?: string;
      sinceSeq?: number;
      mentionsOnly?: boolean;
    }
  | { kind: "check_stall"; swarmId: string; forcePost?: boolean }
  | { kind: "blackboard_graph"; swarmId: string }
  | { kind: "blackboard_hint"; swarmId: string; content: string; creator?: string }
  | { kind: "blackboard_fact"; swarmId: string; description: string; creator?: string }
  | {
      kind: "blackboard_intent";
      swarmId: string;
      fromFacts: string[];
      description: string;
      creator?: string;
    }
  | {
      kind: "blackboard_conclude";
      swarmId: string;
      intentId: string;
      description?: string;
      creator?: string;
      forcePrompt?: boolean;
    }
  | { kind: "blackboard_abandon"; swarmId: string; intentId: string; reason?: string }
  | {
      kind: "blackboard_complete";
      swarmId: string;
      fromFacts: string[];
      description: string;
      creator?: string;
    }
  | {
      kind: "blackboard_control";
      swarmId: string;
      op: BlackboardControlOp;
      config?: Partial<BlackboardConfig>;
    }
  | { kind: "status"; swarmId: string }
  | { kind: "models"; workspace?: string }
  | {
      kind: "model";
      swarmId: string;
      name: string;
      model: string;
      effort?: string;
      agent?: string;
      accountId?: string;
      reason?: string;
      caller?: string;
      force?: boolean;
    }
  | { kind: "kill"; swarmId: string; name: string; forceCleanupWorktree?: boolean; caller?: string }
  | {
      kind: "channel";
      swarmId: string;
      op: SwarmChannelOp;
      channel?: string;
      topic?: string;
      name?: string;
    }
  | { kind: "archive"; swarmId: string }
  | { kind: "delete"; swarmId: string };

export type SwarmActionResult = {
  ok: boolean;
  swarms?: SwarmSummary[] | null;
  swarm?: SwarmDetail | null;
  members?: SwarmMember[] | null;
  posts?: SwarmPost[] | null;
  channels?: SwarmChannel[] | null;
  models?: SwarmModelsCatalog | null;
  blackboard?: SwarmBlackboard | null;
  parked?: boolean | null;
  wakeNow?: boolean | null;
  stall?: SwarmStallReport | null;
  yaml?: string | null;
  warning?: string | null;
  error?: SwarmActionError | null;
};

export type SwarmChangedEvent = {
  kind: SwarmAction["kind"];
  swarmId?: string;
  swarms?: SwarmSummary[];
  swarm?: SwarmDetail;
};

export type SwarmScreenshotReadResult = {
  ok: boolean;
  dataUrl?: string;
  mimeType?: string;
  error?: string;
};

const SWARM_ACTION_KINDS = new Set<SwarmAction["kind"]>([
  "list",
  "get",
  "create",
  "title",
  "overview_set",
  "add",
  "post",
  "read",
  "wait",
  "check_stall",
  "blackboard_graph",
  "blackboard_hint",
  "blackboard_fact",
  "blackboard_intent",
  "blackboard_conclude",
  "blackboard_abandon",
  "blackboard_complete",
  "blackboard_control",
  "status",
  "models",
  "model",
  "kill",
  "channel",
  "archive",
  "delete",
]);

const SWARM_CHANNEL_OPS = new Set<SwarmChannelOp>([
  "create",
  "list",
  "subscribe",
  "unsubscribe",
  "archive",
]);

const SWARM_BLACKBOARD_CONTROL_OPS = new Set<BlackboardControlOp>([
  "pause",
  "resume",
  "trigger_reason",
  "update_config",
]);

const SWARM_MUTATION_KINDS = new Set<SwarmAction["kind"]>([
  "create",
  "title",
  "overview_set",
  "add",
  "post",
  "wait",
  "check_stall",
  "blackboard_hint",
  "blackboard_fact",
  "blackboard_intent",
  "blackboard_conclude",
  "blackboard_abandon",
  "blackboard_complete",
  "blackboard_control",
  "model",
  "kill",
  "archive",
  "delete",
]);

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function requireNonEmptyString(value: unknown, label: string, maxLength = 20_000): string {
  if (typeof value !== "string") {
    throw new Error(`${label}无效 / Invalid ${label}`);
  }
  const trimmed = value.trim();
  if (!trimmed || trimmed.length > maxLength || value.includes("\0")) {
    throw new Error(`${label}无效 / Invalid ${label}`);
  }
  return trimmed;
}

export function isSwarmMutationAction(action: SwarmAction): boolean {
  if (action.kind === "channel") {
    return action.op !== "list";
  }
  return SWARM_MUTATION_KINDS.has(action.kind);
}

export function swarmActionRequest(value: unknown): SwarmAction {
  if (!isRecord(value) || typeof value["kind"] !== "string" || !SWARM_ACTION_KINDS.has(value["kind"] as SwarmAction["kind"])) {
    throw new Error("Swarm 请求无效 / Invalid swarm request");
  }
  const kind = value["kind"] as SwarmAction["kind"];
  switch (kind) {
    case "list":
    case "models":
      break;
    case "get":
    case "read":
    case "wait":
    case "check_stall":
    case "blackboard_graph":
    case "status":
    case "archive":
    case "delete":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      break;
    case "blackboard_hint":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["content"], "提示内容", 200_000);
      break;
    case "blackboard_fact":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["description"], "事实描述", 200_000);
      break;
    case "blackboard_intent":
    case "blackboard_complete":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["description"], "目标或意图描述", 200_000);
      if (!Array.isArray(value["fromFacts"])) {
        throw new Error("fromFacts 必须为字符串数组 / fromFacts must be a string array");
      }
      break;
    case "blackboard_conclude":
    case "blackboard_abandon":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["intentId"], "意图 ID", 200);
      break;
    case "blackboard_control":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      if (
        typeof value["op"] !== "string" ||
        !SWARM_BLACKBOARD_CONTROL_OPS.has(value["op"] as BlackboardControlOp)
      ) {
        throw new Error("黑板控制操作无效 / Invalid blackboard control op");
      }
      break;
    case "create":
      requireNonEmptyString(value["goal"], "Swarm 目标", 65_536);
      requireNonEmptyString(value["workspace"], "工作区路径", 4096);
      requireNonEmptyString(value["agent"], "Agent", 80);
      break;
    case "title":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["title"], "Swarm 标题", 500);
      break;
    case "overview_set":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      if (!isRecord(value["overview"])) {
        throw new Error("Swarm 概览无效 / Invalid swarm overview");
      }
      break;
    case "add":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["name"], "成员名称", 100);
      requireNonEmptyString(value["brief"], "任务说明", 200_000);
      break;
    case "post":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["text"], "消息内容", 200_000);
      break;
    case "model":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["name"], "成员名称", 100);
      requireNonEmptyString(value["model"], "模型", 300);
      break;
    case "kill":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      requireNonEmptyString(value["name"], "成员名称", 100);
      break;
    case "channel":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
      if (typeof value["op"] !== "string" || !SWARM_CHANNEL_OPS.has(value["op"] as SwarmChannelOp)) {
        throw new Error("频道操作无效 / Invalid channel operation");
      }
      break;
  }
  return value as SwarmAction;
}

export function swarmActionResult(value: unknown): SwarmActionResult {
  if (!isRecord(value) || typeof value["ok"] !== "boolean") {
    throw new Error("Swarm 响应格式无效 / Invalid swarm response format");
  }
  const rawError = value["error"];
  let error: SwarmActionError | null | undefined;
  if (rawError === null || rawError === undefined) {
    error = rawError;
  } else if (typeof rawError === "string") {
    error = { code: "error", message: rawError };
  } else if (isRecord(rawError) && typeof rawError["message"] === "string") {
    error = {
      code: typeof rawError["code"] === "string" ? rawError["code"] : "error",
      message: rawError["message"],
    };
  } else {
    throw new Error("Swarm 错误响应格式无效 / Invalid swarm error format");
  }
  if (!value["ok"] && !error) {
    error = { code: "error", message: "Swarm 操作失败 / Swarm action failed" };
  }
  return {
    ...(value as Omit<SwarmActionResult, "error">),
    ...(error !== undefined ? { error } : {}),
  };
}
