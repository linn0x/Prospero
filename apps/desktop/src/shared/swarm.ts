export type SwarmStatus = "active" | "completed" | "archived";
export type SwarmMemberRole = "coordinator" | "worker";
export type SwarmMemberState = "working" | "waiting" | "stopped" | "killed";
export type SwarmWorkspaceMode = "inherit" | "share" | "branch";
export type SwarmPostKind = "post" | "brief" | "status" | "done" | "model_switch" | "system";
export type SwarmChannelOp = "create" | "list" | "subscribe" | "unsubscribe" | "archive";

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
  coordinatorSessionId: string;
  memberCount: number;
  workingCount: number;
  waitingCount: number;
  postCount: number;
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
  lastSeenSeq: number;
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
    }
  | { kind: "title"; swarmId: string; title: string }
  | { kind: "overview_set"; swarmId: string; overview: SwarmOverview }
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
  | { kind: "read"; swarmId: string; channel?: string; sinceSeq?: number; limit?: number }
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
    }
  | { kind: "kill"; swarmId: string; name: string; forceCleanupWorktree?: boolean }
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

const SWARM_MUTATION_KINDS = new Set<SwarmAction["kind"]>([
  "create",
  "title",
  "overview_set",
  "add",
  "post",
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
    case "status":
    case "archive":
    case "delete":
      requireNonEmptyString(value["swarmId"], "Swarm ID", 200);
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
