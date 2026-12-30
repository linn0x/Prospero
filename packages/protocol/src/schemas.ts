/**
 * Prospero Protocol v0 — zod schema(类型的单一来源)。
 * daemon 校验 C2S,客户端校验 S2C;类型经 z.infer 从这里导出。
 */
import { z } from "zod";
import type { ExecutionRecord, OperationView, ErrorBody } from "./rust-daemon.js";
import { fromB64 } from "./b64.js";
import { ProtocolError } from "./errors.js";
import { RelayPairingSchema } from "./relay.js";

export const AgentKindSchema = z.enum([
  "shell",
  "claude",
  "codex",
  "deepseek",
  "opencode",
  "pi",
  "agy",
  "grok",
  "trae",
  "custom",
]);

/** 第一批支持独立账号环境的 Code Agent。 */
export const CodeAgentKindSchema = z.enum(["claude", "codex", "opencode", "pi", "agy"]);

/** Claude managed accounts support either a subscription token or a Console API key. */
export const AgentCredentialKindSchema = z.enum(["oauth_token", "api_key"]);

/** 外部 API Profile 按 Agent 的原生兼容协议连接，不另造一套 Agent。 */
export const AgentApiProviderSchema = z.enum(["anthropic_compatible", "openai_compatible"]);

export const AgentApiProtocolSchema = z.enum([
  "openai_chat_completions",
  "openai_responses",
  "anthropic",
]);

export const AgentExecutionEngineSchema = z.enum(["codex", "claude", "opencode", "pi", "agy"]);
export const AgentReasoningEffortSchema = z.enum(["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]);
export const AgentAccountCapabilitiesSchema = z.object({
  sessionKinds: z.array(z.enum(["pty", "structured"])).max(2),
  plan: z.boolean(),
  resume: z.boolean(),
  modelSelection: z.boolean(),
  reasoningEffort: z.boolean(),
});
export const AgentModelCapabilitiesSchema = z.object({
  contextWindow: z.number().int().positive().max(100_000_000).optional(),
  maxOutputTokens: z.number().int().positive().max(100_000_000).optional(),
  tools: z.boolean().optional(),
  vision: z.boolean().optional(),
  reasoning: z.boolean().optional(),
  supportedEfforts: z.array(AgentReasoningEffortSchema).max(10).optional(),
}).refine((value) => value.contextWindow === undefined || value.maxOutputTokens === undefined ||
  value.maxOutputTokens <= value.contextWindow, { message: "maxOutputTokens must not exceed contextWindow" });
const AgentApiValidationCheckSchema = z.enum(["passed", "failed", "not_tested"]);
const AgentModelCapabilitySupportValueSchema = z.enum(["enforced", "unsupported"]);
/** Reports only explicitly declared capabilities; enforcement is engine-specific. */
export const AgentModelCapabilitySupportSchema = z.object({
  contextWindow: AgentModelCapabilitySupportValueSchema.optional(),
  maxOutputTokens: AgentModelCapabilitySupportValueSchema.optional(),
  tools: AgentModelCapabilitySupportValueSchema.optional(),
  vision: AgentModelCapabilitySupportValueSchema.optional(),
  reasoning: AgentModelCapabilitySupportValueSchema.optional(),
});
/** A separate, isolated native-engine execution check, never inferred from a wire probe. */
export const AgentApiEngineValidationSchema = z.object({
  status: z.enum(["passed", "failed"]),
  checkedAt: z.number().int().nonnegative(),
  engine: AgentExecutionEngineSchema,
  cliVersion: z.string().min(1).max(100).optional(),
  checks: z.object({
    runtime: AgentApiValidationCheckSchema,
    configuration: AgentApiValidationCheckSchema,
    streaming: AgentApiValidationCheckSchema,
    tools: AgentApiValidationCheckSchema,
  }),
  code: z.string().min(1).max(100).optional(),
  detail: z.string().max(1000),
  latencyMs: z.number().nonnegative().optional(),
}).refine((value) => value.status !== "passed" || Object.values(value.checks).every((check) => check === "passed"),
  { message: "passed engine validation requires all checks to pass" });
export const AgentApiValidationSchema = z.object({
  status: z.enum(["passed", "failed"]),
  checkedAt: z.number().int().nonnegative(),
  engine: AgentExecutionEngineSchema,
  checks: z.object({
    runtime: AgentApiValidationCheckSchema,
    streaming: AgentApiValidationCheckSchema,
    tools: AgentApiValidationCheckSchema,
  }),
  code: z.string().min(1).max(100).optional(),
  detail: z.string().max(1000),
  latencyMs: z.number().nonnegative().optional(),
}).refine((value) => value.status !== "passed" || Object.values(value.checks).every((check) => check === "passed"),
  { message: "passed validation requires all checks to pass" });

/** 只同步可展示的连接元数据；API Key 永远不进入协议快照。 */
export const ApiHeadersSchema = z.record(z.string().regex(/^[!#$%&'*+.^_`|~0-9A-Za-z-]{1,100}$/), z.string().max(8192).regex(/^[\x20-\x7e]*$/))
  .refine(headers => Object.keys(headers).length <= 32, "最多配置 32 个 Header / At most 32 headers")
  .refine(headers => new Set(Object.keys(headers).map(name => name.toLowerCase())).size === Object.keys(headers).length, "Header 名称不能重复 / Duplicate header names")
  .refine(headers => !Object.keys(headers).some(name => ["authorization", "x-api-key", "host", "content-length", "transfer-encoding", "connection", "upgrade", "expect", "trailer", "te", "proxy-authorization", "proxy-connection"].includes(name.toLowerCase())), "认证头请使用 API Key，不能覆盖传输头 / Use API Key for authentication; transport headers cannot be overridden");

export const AgentApiProfileSchema = z.object({
  provider: AgentApiProviderSchema,
  protocol: AgentApiProtocolSchema.optional(),
  baseUrl: z.string().url().max(2000),
  model: z.string().min(1).max(300),
  modelCapabilities: AgentModelCapabilitiesSchema.optional(),
  headers: ApiHeadersSchema.optional(),
});

export const AgentAccountStatusSchema = z.enum([
  "signed_in",
  "signed_out",
  "unavailable",
  "error",
]);

/**
 * Prospero 只同步账号元数据和 CLI 自己报告的登录状态，不在快照中同步 token/key。
 * managed=false 是兼容既有 ~/.codex / ~/.claude 的本机默认环境，不能删除。
 */
export const ModelSourceBindingSchema = z.object({
  sourceId: z.string().min(1).max(100),
  routeId: z.string().min(1).max(100),
  revision: z.number().int().positive(),
  sourceName: z.string().max(80),
  routeName: z.string().max(80),
  credentialId: z.string().min(1).max(100).optional(),
  credentialName: z.string().max(80).optional(),
  multiCredential: z.boolean().optional(),
  legacy: z.boolean(),
  current: z.boolean(),
});

export const AgentAccountSchema = z.object({
  id: z.string().min(1).max(100),
  agent: CodeAgentKindSchema,
  name: z.string().min(1).max(80),
  managed: z.boolean(),
  isDefault: z.boolean(),
  status: AgentAccountStatusSchema,
  /** 已配置的第三方 API；缺省表示官方 CLI 账号环境。 */
  apiProfile: AgentApiProfileSchema.optional(),
  modelSource: ModelSourceBindingSchema.optional(),
  /** Invalid persisted profiles remain visible and repairable without exposing malformed data. */
  apiProfileError: z.string().max(1000).optional(),
  engine: AgentExecutionEngineSchema.optional(),
  capabilities: AgentAccountCapabilitiesSchema.optional(),
  apiValidation: AgentApiValidationSchema.optional(),
  apiEngineValidation: AgentApiEngineValidationSchema.optional(),
  modelCapabilitySupport: AgentModelCapabilitySupportSchema.optional(),
  authMethod: z.string().max(200).optional(),
  detail: z.string().max(1000).optional(),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
  activeSessions: z.number().int().nonnegative(),
});

export const SessionStatusSchema = z.enum([
  "starting",
  "running",
  "waiting_approval",
  "waiting_input",
  "idle",
  "completed",
  "done",
  "died",
]);

const b64Key32 = z.string().refine(
  (s) => {
    try {
      return fromB64(s).length === 32;
    } catch {
      return false;
    }
  },
  { message: "expected base64-encoded 32-byte key" },
);

const cols = z.number().int().min(2).max(1000);
const rows = z.number().int().min(2).max(1000);
const sid = z.string().min(1);
const seq = z.number().int().nonnegative();

/**
 * 会话轨道:
 * - pty:终端镜像(通用轨,任何 CLI 都能跑)
 * - structured:结构化事件流(聊天 UI + 一键审批),由 agent 适配器驱动
 */
export const SessionKindSchema = z.enum(["pty", "structured"]);

/**
 * 审批策略。
 *
 * - strict:每次工具调用都问(最初的行为)
 * - standard:只读工具自动放行,改文件/执行命令/联网仍然问
 * - yolo:全部自动批准
 *
 * 为什么不是布尔开关:实际的痛点是"读操作太多、把人训练成盲批",
 * 而不是"审批本身多余"。standard 才是大多数时候真正想要的,
 * yolo 是明确知道自己在干什么时的选择。
 *
 * strict/standard 在【我们这一层】审批，保留完整审计。YOLO 对 Codex 还会同步
 * `never + dangerFullAccess`；只自动点批准却不解除 sandbox，会让 Docker 等资源
 * 继续被拒，形成“界面是 YOLO、实际不是”的假开关。工具事件仍照常记录。
 */
export const ApprovalPolicySchema = z.enum(["strict", "standard", "yolo"]);

/** 忙碌会话的新消息如何送达。省略 = 空闲立即发、忙碌进入队尾。 */
export const ChatDeliverySchema = z.enum(["auto", "queue", "steer"]);

/** 输入框远程补全：文件来自会话项目，Skill 来自 daemon 的统一注册表。 */
export const ChatSuggestionKindSchema = z.enum(["file", "skill"]);
export const ChatSuggestionSchema = z.object({
  kind: ChatSuggestionKindSchema,
  /** 插入输入框的项目相对路径或 Skill 名称；绝不把服务端绝对路径发给客户端。 */
  value: z.string().min(1).max(4096),
  label: z.string().min(1).max(500),
  detail: z.string().max(1000).optional(),
});

/** Agent 原生模型目录。id/effort 都来自后端实时能力，不在客户端硬编码。 */
export const AgentModelSchema = z.object({
  id: z.string().min(1).max(300),
  label: z.string().min(1).max(300),
  description: z.string().max(2000).optional(),
  supportedEfforts: z.array(z.string().min(1).max(100)).max(20),
  defaultEffort: z.string().min(1).max(100).optional(),
  isDefault: z.boolean().optional(),
});

export const AgentPresetSchema = z.object({
  id: z.string().min(1).max(300),
  name: z.string().min(1).max(300),
  description: z.string().max(2000).optional(),
  isDefault: z.boolean().optional(),
  custom: z.boolean().optional(),
});

/** Agent 原生协作模式。当前 Codex/Claude 都提供 default 与 plan。 */
export const AgentModeSchema = z.object({
  id: z.string().min(1).max(100),
  label: z.string().min(1).max(200),
  description: z.string().max(1000).optional(),
});

/** 会话当前暴露给 GUI 的原生控制能力；未实现的 Agent 不伪装成支持。 */
export const AgentControlsSchema = z.object({
  compact: z.boolean(),
  model: z.boolean(),
  mode: z.boolean(),
  currentModel: z.string().min(1).max(300).optional(),
  currentEffort: z.string().min(1).max(100).optional(),
  currentMode: z.string().min(1).max(100).optional(),
});

export const SubagentStatusSchema = z.enum([
  "starting",
  "running",
  "waiting_input",
  "idle",
  "completed",
  "failed",
  "stopped",
]);

/** Native Agent SDK summaries must be bounded before they enter a wire event. */
export const MAX_SUBAGENT_SUMMARY_CHARS = 10_000;

/**
 * 单个会话最多同步多少个子 Agent。客户端用它校验入站帧,daemon 用它截断出站帧 ——
 * 两边必须读同一个常量:曾经这里是各写各的字面量,于是一个 106 个子 Agent 的会话
 * 让 hello.ok 整帧校验失败,手机每次连上都被自己的解析器踢掉,直连和中继一起挂。
 */
export const MAX_SUBAGENTS_PER_SESSION = 100;

/** 主会话下的可查看子 Agent。id 是后端可定向投递的原生身份。 */
export const SubagentInfoSchema = z.object({
  id: z.string().min(1).max(500),
  name: z.string().min(1).max(300),
  role: z.string().max(300).optional(),
  task: z.string().max(10000).optional(),
  status: SubagentStatusSchema,
  canMessage: z.boolean(),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
  preview: z.string().max(1000).optional(),
});

export const QueuedChatMessageSchema = z.object({
  id: z.string().min(1),
  text: z.string(),
  kind: z.enum(["queue", "guide"]),
  createdAt: z.number().int().nonnegative(),
  attachmentCount: z.number().int().nonnegative(),
});

export const NativeSessionSchema = z.object({
  outputStartSeq: z.number().int().nonnegative().optional(),
  runtimeId: z.string().min(1).max(256),
  nativeId: z.string().min(1).max(256).nullable(),
  managed: z.boolean(),
  state: z.enum(["binding", "running", "archiving", "archived", "resuming", "failed"]),
  error: z.string().nullable(),
});

export const SessionInfoSchema = z.object({
  revision: z.number().int().nonnegative().optional(),
  archived: z.boolean().optional(),
  nativeSession: NativeSessionSchema.optional(),
  id: sid,
  agent: AgentKindSchema,
  kind: SessionKindSchema,
  title: z.string(),
  cwd: z.string(),
  status: SessionStatusSchema,
  createdAt: z.number().int().nonnegative(),
  cols,
  rows,
  /** Code Agent 的隔离账号；旧会话/旧 daemon 可省略。 */
  accountId: z.string().min(1).max(100).optional(),
  accountName: z.string().min(1).max(80).optional(),
  /** 结构化会话:当前是否有待处理审批 */
  pendingPermissions: z.number().int().nonnegative().optional(),
  /** 结构化会话:当前有多少组 Agent 主动提问等待回答。 */
  pendingQuestions: z.number().int().nonnegative().optional(),
  /** 当前审批策略;放宽时 UI 必须显著提示 */
  approvalPolicy: ApprovalPolicySchema.optional(),
  model: z.string().max(300).optional(),
  effort: z.string().max(80).optional(),
  /** 最后一条助手消息的摘要,用于会话列表预览 */
  preview: z.string().optional(),
  /** 本轮开始时间戳,客户端据此显示"运行 12s" */
  busySince: z.number().int().nonnegative().optional(),
  agentState: z.enum(["waiting", "working", "finished"]).optional(),
  agentStateAt: z.number().int().nonnegative().optional(),
  /** 忙碌时等待发送的消息；正文用于手机展示与取消。 */
  messageQueue: z.array(QueuedChatMessageSchema).max(50).optional(),
  /** 原生 Agent 控制（压缩、模型选择）；PTY 与尚未实现的适配器可省略。 */
  agentControls: AgentControlsSchema.optional(),
  /** 生命周期内发现的子 Agent；客户端在项目会话管理中作为子会话展示。 */
  subagents: z.array(SubagentInfoSchema).max(MAX_SUBAGENTS_PER_SESSION).optional(),
  /** 会话累计用量(所有轮次之和) */
  totals: z
    .object({
      costUsd: z.number().nonnegative(),
      inputTokens: z.number().int().nonnegative(),
      outputTokens: z.number().int().nonnegative(),
    })
    .optional(),
});

export const HostInfoSchema = z.object({
  name: z.string(),
  daemonVersion: z.string(),
  /** daemon 当前最高版本；兼容窗口与本次实际版本分别见下面两个字段。 */
  protocolVersion: z.number().int().nonnegative(),
  minimumProtocolVersion: z.number().int().nonnegative().optional(),
  negotiatedProtocolVersion: z.number().int().nonnegative().optional(),
  /** 功能按能力开关降级，旧客户端会自动忽略这个可选字段。 */
  capabilities: z.array(z.string().min(1).max(200)).max(100).optional(),
  /** 系统与硬件 —— 手机上想知道"我那台 Mac 现在怎么样" */
  platform: z.string().optional(),
  osVersion: z.string().optional(),
  arch: z.string().optional(),
  cpus: z.number().int().positive().optional(),
  /** 内存总量 / 可用,字节 */
  memTotal: z.number().nonnegative().optional(),
  memFree: z.number().nonnegative().optional(),
  /** 系统已运行秒数 */
  uptimeSec: z.number().nonnegative().optional(),
  /** 1/5/15 分钟平均负载 */
  loadAvg: z.array(z.number()).optional(),
  /** daemon 自身启动时间戳,判断它跑了多久 */
  daemonStartedAt: z.number().int().nonnegative().optional(),
  /** 会话是否托管在 tmux(决定 daemon 重启会不会丢会话) */
  tmuxManaged: z.boolean().optional(),
});

// ---------------------------------------------------------------- C → S

export const C2SHelloSchema = z.object({
  type: z.literal("hello"),
  token: z.string().min(16),
  /** 客户端设备身份 X25519 公钥(base64),预留给按设备撤销/审计 */
  clientPubKey: b64Key32,
  clientInfo: z.object({
    /** desktop is a first-class Prospero client, not a local-daemon shortcut. */
    platform: z.enum(["ios", "android", "desktop"]),
    appVersion: z.string(),
    /** After an encrypted hello.ok advertising box.binary.v1, send the same NaCl box as a binary WS message. */
    binaryBox: z.boolean().optional(),
    /** After box.lanes.v1, binary frames carry the lane before the box. */
    boxLanes: z.boolean().optional(),
    /** Accept lossless term.output.ansi when the daemon advertises terminal.utf8.v1. */
    terminalUtf8: z.boolean().optional(),
  }),
});

/**
 * 应用层保活。它和 pong 都必须经 SecureChannel 加密，relay 只能观察到
 * 密文大小与时序，不能伪造一个会被应用接受的响应。
 */
export const C2SConnectionPingSchema = z.object({
  type: z.literal("connection.ping"),
  /** 请求/响应关联 ID，不含时间、地址或任何身份信息。 */
  id: z.string().min(1).max(128),
});

export const C2SSessionCreateSchema = z.object({
  type: z.literal("session.create"),
  /** Opt-in correlated completion; gated by session.create-result.v1. */
  requestId: z.string().min(1).max(100).optional(),
  agent: AgentKindSchema,
  /** 仅 Claude Code / Codex 有效；cwd 仍是所选项目，不随账号改变。 */
  accountId: z.string().min(1).max(100).optional(),
  /** 省略 = strict */
  approvalPolicy: ApprovalPolicySchema.optional(),
  /** 省略时由 daemon 按 agent 能力决定(有适配器的走 structured) */
  kind: SessionKindSchema.optional(),
  cwd: z.string().optional(),
  /** agent === "custom" 时的完整命令行 */
  command: z.string().optional(),
  /** 结构化会话的初始协作模式；Plan 会从第一轮起生效。 */
  mode: z.enum(["default", "plan"]).optional(),
  /** 结构化会话从首轮起使用的原生模型；值来自 launch.models.get。 */
  model: z.string().min(1).max(300).optional(),
  /** 所选模型的推理强度；不单独存在，避免落到未知默认模型上。 */
  effort: z.string().min(1).max(100).optional(),
  /** DeepSeek Harness 会话启动时固定的 Agent 预设。 */
  agentPreset: z.string().min(1).max(300).optional(),
  /** 接回 Agent 已经保存在本机的原生对话。 */
  resume: z
    .object({
      id: z.string().min(1).max(500),
      title: z.string().min(1).max(500).optional(),
      /** 仅 Codex：用户确认原对话被占用后，显式创建独立 thread 副本。 */
      fork: z.literal(true).optional(),
    })
    .optional(),
  /** 创建一条编排 Run，并将这个新会话登记为协调者。 */
  goal: z.string().trim().min(1).max(20_000).optional(),
  cols,
  rows,
});

/** 可由 Prospero 接回的 Agent 原生本机对话。 */
export const ResumableConversationSchema = z.object({
  id: z.string().min(1).max(500),
  agent: z.enum(["claude", "codex", "deepseek", "pi", "agy"]),
  title: z.string().min(1).max(500),
  preview: z.string().max(4000).optional(),
  cwd: z.string().min(1),
  createdAt: z.number().int().nonnegative().optional(),
  updatedAt: z.number().int().nonnegative(),
});

export const C2SConversationSearchSchema = z.object({
  type: z.literal("conversation.search"),
  requestId: z.string().min(1).max(100),
  agent: z.enum(["claude", "codex", "deepseek", "pi", "agy"]),
  /** 搜索对应隔离环境中的原生会话历史。 */
  accountId: z.string().min(1).max(100).optional(),
  /** 空字符串表示列出最近对话。 */
  query: z.string().max(300),
  limit: z.number().int().min(1).max(50).optional(),
});

export const C2SAgentAccountsListSchema = z.object({
  type: z.literal("agent.accounts.list"),
  requestId: z.string().min(1).max(100),
});

export const C2SAgentAccountCreateSchema = z.object({
  type: z.literal("agent.account.create"),
  requestId: z.string().min(1).max(100),
  agent: CodeAgentKindSchema,
  name: z.string().trim().min(1).max(80),
});

/** 创建隔离的第三方 API Profile。daemon 收到后将 key 写入系统安全存储。 */
export const C2SAgentAccountApiCreateSchema = z.object({
  type: z.literal("agent.account.api.create"),
  requestId: z.string().min(1).max(100),
  agent: CodeAgentKindSchema,
  name: z.string().trim().min(1).max(80),
  provider: AgentApiProviderSchema.optional(),
  protocol: AgentApiProtocolSchema.optional(),
  baseUrl: z.string().trim().url().max(2000),
  model: z.string().trim().min(1).max(300),
  apiKey: z.string().trim().min(1).max(8192),
  modelCapabilities: AgentModelCapabilitiesSchema.optional(),
});

/** 更新 API Profile 的连接地址、模型与凭据；不会读取或回传既有 key。 */
export const C2SAgentAccountApiConfigureSchema = z.object({
  type: z.literal("agent.account.api.configure"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
  name: z.string().trim().min(1).max(80).optional(),
  provider: AgentApiProviderSchema.optional(),
  protocol: AgentApiProtocolSchema.optional(),
  baseUrl: z.string().trim().url().max(2000).optional(),
  model: z.string().trim().min(1).max(300).optional(),
  apiKey: z.string().max(8192).optional(),
  modelCapabilities: AgentModelCapabilitiesSchema.nullable().optional(),
});

export const C2SAgentAccountApiTestSchema = z.object({
  type: z.literal("agent.account.api.test"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
  scope: z.enum(["protocol", "engine"]).optional(),
});

export const C2SAgentAccountApiModelsGetSchema = z.object({
  type: z.literal("agent.account.api.models.get"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100).optional(),
  protocol: AgentApiProtocolSchema.optional(),
  baseUrl: z.string().trim().url().max(2000).optional(),
  apiKey: z.string().trim().min(1).max(8192).optional(),
  headers: ApiHeadersSchema.optional(),
}).strict();

export const C2SAgentAccountConfigGetSchema = z.object({
  type: z.literal("agent.account.config.get"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
}).strict();

export const C2SAgentAccountConfigSetSchema = z.object({
  type: z.literal("agent.account.config.set"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
  documentId: z.string().regex(/^[a-z][a-z0-9-]{0,79}$/),
  revision: z.string().regex(/^[a-f0-9]{64}$/),
  content: z.string().max(16_384).optional(),
  defaultModel: z.string().max(300).nullable().optional(),
  defaultEffort: AgentReasoningEffortSchema.nullable().optional(),
  proxyUrl: z.string().max(2000).nullable().optional(),
  noProxy: z.string().max(1000).nullable().optional(),
  env: z.record(z.string().regex(/^[A-Za-z_][A-Za-z0-9_]{0,127}$/), z.string().max(4096)).nullable().optional(),
}).strict();

export const AgentAccountFeatureErrorSchema = z.object({
  code: z.enum(["authentication", "unsupported", "network", "timeout", "invalid_format", "empty_catalog", "limit_exceeded", "invalid_request", "not_found", "forbidden", "conflict", "in_use", "syntax", "invalid_config", "storage", "busy"]),
  message: z.string().min(1).max(500),
  line: z.number().int().positive().optional(),
  column: z.number().int().positive().optional(),
});

export const AgentApiCatalogModelSchema = z.object({
  id: z.string().min(1).max(300),
  label: z.string().max(300).optional(),
  owner: z.string().max(300).optional(),
  description: z.string().max(1000).optional(),
  modelCapabilities: AgentModelCapabilitiesSchema.optional(),
});

export const AgentAccountConfigSchema = z.object({
  accountId: z.string().min(1).max(100),
  documents: z.array(z.object({
    id: z.string().min(1).max(80),
    label: z.string().min(1).max(120),
    format: z.enum(["yaml", "toml"]),
    content: z.string().max(16_384),
    revision: z.string().regex(/^[a-f0-9]{64}$/),
    writable: z.boolean(),
    generated: z.boolean(),
    editableKeys: z.array(z.string().max(80)).max(20),
  })).max(4),
  defaultEffort: AgentReasoningEffortSchema.optional(),
  defaultModel: z.string().min(1).max(300).optional(),
  proxyUrl: z.string().max(2000).optional(),
  noProxy: z.string().max(1000).optional(),
  env: z.record(z.string(), z.string()).optional(),
  supportedEfforts: z.array(AgentReasoningEffortSchema).max(10),
  appliesTo: z.literal("new_sessions"),
  activeSessions: z.number().int().nonnegative(),
});

export const S2CAgentAccountApiModelsResultSchema = z.object({
  type: z.literal("agent.account.api.models.result"),
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
  models: z.array(AgentApiCatalogModelSchema).max(1000),
  error: AgentAccountFeatureErrorSchema.optional(),
});

export const S2CAgentAccountConfigResultSchema = z.object({
  type: z.literal("agent.account.config.result"),
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
  config: AgentAccountConfigSchema.optional(),
  error: AgentAccountFeatureErrorSchema.optional(),
});

const modelSourceId = z.string().regex(/^[A-Za-z0-9-]{1,100}$/);
const modelSourceName = z.string().trim().min(1).max(80).regex(/^[^\u0000-\u001f\u007f]+$/);
const modelSourceRevision = z.number().int().positive();
export const ModelSourceEndpointSchema = z.object({ protocol: AgentApiProtocolSchema, baseUrl: z.string().trim().url().max(2000), headers: ApiHeadersSchema.optional() }).strict();
export const ModelSourceRouteSchema = z.object({
  id: modelSourceId,
  name: modelSourceName,
  model: z.string().trim().min(1).max(300).regex(/^[^\u0000-\u001f\u007f]+$/),
  protocol: AgentApiProtocolSchema,
  credentialId: modelSourceId,
  enabled: z.boolean(),
  modelCapabilities: AgentModelCapabilitiesSchema.optional(),
  defaultEffort: AgentReasoningEffortSchema.optional(),
}).strict();
export const ModelSourceSchema = z.object({
  id: modelSourceId,
  name: modelSourceName,
  revision: modelSourceRevision,
  enabled: z.boolean(),
  endpoints: z.array(ModelSourceEndpointSchema).min(1).max(3),
  credentials: z.array(z.object({ id: modelSourceId, name: modelSourceName, revision: modelSourceRevision })).max(32),
  routes: z.array(ModelSourceRouteSchema).max(500),
  defaultRouteId: modelSourceId.optional(),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
});
export const ModelSourceMigrationSchema = z.object({
  id: modelSourceId,
  name: modelSourceName,
  protocol: AgentApiProtocolSchema,
  baseUrl: z.string().max(2000),
  credentialCount: z.number().int().positive(),
  accounts: z.array(z.object({ id: modelSourceId, name: modelSourceName, model: z.string().max(300) })).min(1).max(500),
});
const modelSourceWrite = { sourceId: modelSourceId, revision: modelSourceRevision };
export const ModelSourceActionSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("list") }).strict(),
  z.object({ kind: z.literal("create"), operationId: modelSourceId.optional(), name: modelSourceName, endpoints: z.array(ModelSourceEndpointSchema).min(1).max(3), credential: z.object({ name: modelSourceName, apiKey: z.string().trim().min(1).max(8192) }).strict(), routes: z.array(ModelSourceRouteSchema.omit({ id: true, credentialId: true })).max(100).optional() }).strict(),
  z.object({ kind: z.literal("update"), ...modelSourceWrite, name: modelSourceName.optional(), enabled: z.boolean().optional(), endpoints: z.array(ModelSourceEndpointSchema).min(1).max(3).optional(), defaultRouteId: modelSourceId.optional() }).strict(),
  z.object({ kind: z.literal("credential.set"), ...modelSourceWrite, credentialId: modelSourceId.optional(), name: modelSourceName, apiKey: z.string().trim().min(1).max(8192).optional() }).strict(),
  z.object({ kind: z.literal("credential.remove"), ...modelSourceWrite, credentialId: modelSourceId }).strict(),
  z.object({ kind: z.literal("routes.set"), ...modelSourceWrite, routes: z.array(ModelSourceRouteSchema.omit({ id: true }).extend({ id: modelSourceId.optional() })).min(1).max(500) }).strict(),
  z.object({ kind: z.literal("route.remove"), ...modelSourceWrite, routeId: modelSourceId }).strict(),
  z.object({ kind: z.literal("delete"), ...modelSourceWrite }).strict(),
  z.object({ kind: z.literal("models"), ...modelSourceWrite, protocol: AgentApiProtocolSchema, credentialId: modelSourceId, refresh: z.boolean().optional() }).strict(),
  z.object({ kind: z.literal("bind"), ...modelSourceWrite, routeId: modelSourceId, credentialId: modelSourceId.optional(), agent: CodeAgentKindSchema.optional() }).strict(),
  z.object({ kind: z.literal("migration.preview") }).strict(),
  z.object({ kind: z.literal("migration.apply"), migrationId: modelSourceId, name: modelSourceName, target: z.object(modelSourceWrite).strict().optional() }).strict(),
  z.object({ kind: z.literal("migration.rollback"), accountIds: z.array(modelSourceId).min(1).max(500) }).strict(),
]);
export const C2SModelSourceActionSchema = z.object({ type: z.literal("model.source.action"), requestId: modelSourceId, action: ModelSourceActionSchema }).strict();
export const S2CModelSourceResultSchema = z.object({
  type: z.literal("model.source.result"),
  requestId: modelSourceId,
  ok: z.boolean(),
  sources: z.array(ModelSourceSchema).max(100).optional(),
  models: z.array(AgentApiCatalogModelSchema).max(1000).optional(),
  migrations: z.array(ModelSourceMigrationSchema).max(500).optional(),
  skippedAccounts: z.number().int().nonnegative().optional(),
  accountId: modelSourceId.optional(),
  accounts: z.array(AgentAccountSchema).optional(),
  error: AgentAccountFeatureErrorSchema.optional(),
});

const botIdString = z.string().min(1).max(160);
const botKindSchema = z.enum(["master", "sub"]);
const feishuDomainSchema = z.enum(["feishu", "lark"]);
const feishuGroupTriggerSchema = z.enum(["mention", "all"]);
const feishuAccessPolicySchema = z.enum(["everyone", "admins_dm_all_groups", "admins_only"]);
const feishuConnectionStateSchema = z.enum(["disabled", "connecting", "connected", "reconnecting", "error"]);
const botThreadChannelSchema = z.enum(["desktop", "feishu_p2p", "feishu_group"]);
const botTaskKindSchema = z.enum(["cron", "heartbeat", "one_shot"]);
const botTaskStatusSchema = z.enum(["enabled", "paused", "completed"]);
const botTaskDeliverySchema = z.enum(["primary_thread", "new_side_chat"]);
const botMemoryCategorySchema = z.enum(["profile", "preference", "habit", "project", "rule", "fact"]);
const botMemoryScopeSchema = z.enum(["global", "chat", "user", "member"]);
const botMemorySourceSchema = z.enum(["manual", "auto"]);

const botSourceBindingSchema = z.object({
  sourceId: botIdString,
  routeId: botIdString,
  boundAccountId: botIdString,
}).strict();

const botFeishuAdminSchema = z.object({
  openId: z.string().trim().min(1).max(160),
  name: z.string().max(160).nullish(),
}).passthrough();

const botFeishuInputSchema = z.object({
  enabled: z.boolean(),
  domain: feishuDomainSchema.default("feishu"),
  appId: z.string().max(160),
  appSecret: z.string().max(512).nullish(),
  groupTrigger: feishuGroupTriggerSchema.default("mention"),
  streamingCard: z.boolean().default(true),
  accessPolicy: feishuAccessPolicySchema.default("admins_only"),
  adminUsers: z.array(botFeishuAdminSchema).max(50).default([]),
}).strict();

const botUpsertInputSchema = z.object({
  name: z.string().trim().min(1).max(120),
  avatar: z.string().max(32).default("🤖"),
  description: z.string().max(2000).default(""),
  systemPrompt: z.string().max(20_000).default(""),
  agent: AgentKindSchema,
  accountId: z.string().max(160).nullish(),
  model: z.string().max(300).nullish(),
  effort: z.string().max(40).nullish(),
  sourceBinding: botSourceBindingSchema.nullish(),
  customWorkspace: z.string().max(1000).nullish(),
  allowCrossWorkspace: z.boolean().default(false),
  autoMemory: z.boolean().default(true),
  proactiveNotifications: z.boolean().default(true),
  feishu: botFeishuInputSchema.nullish(),
}).strict();

const botTaskInputSchema = z.object({
  name: z.string().trim().min(1).max(120),
  prompt: z.string().trim().min(1).max(20_000),
  kind: botTaskKindSchema.default("cron"),
  rrule: z.string().max(500).nullish(),
  runAt: z.number().int().nonnegative().nullish(),
  delivery: botTaskDeliverySchema.nullish(),
  notifyApp: z.boolean().nullish(),
  notifyFeishuChatId: z.string().max(160).nullish(),
}).strict();

const botTaskUpdateInputSchema = z.object({
  name: z.string().trim().min(1).max(120).nullish(),
  prompt: z.string().trim().min(1).max(20_000).nullish(),
  kind: botTaskKindSchema.nullish(),
  rrule: z.string().max(500).nullish(),
  runAt: z.number().int().nonnegative().nullish(),
  delivery: botTaskDeliverySchema.nullish(),
  notifyApp: z.boolean().nullish(),
  notifyFeishuChatId: z.string().max(160).nullish(),
  status: botTaskStatusSchema.nullish(),
}).strict();

export const BotActionSchema = z.discriminatedUnion("kind", [
  z.object({ kind: z.literal("list") }).strict(),
  z.object({ kind: z.literal("create"), input: botUpsertInputSchema }).strict(),
  z.object({ kind: z.literal("update"), botId: botIdString, input: botUpsertInputSchema }).strict(),
  z.object({ kind: z.literal("delete"), botId: botIdString }).strict(),
  z.object({ kind: z.literal("thread.create"), botId: botIdString, title: z.string().max(200).nullish() }).strict(),
  z.object({ kind: z.literal("thread.adopt"), botId: botIdString, sessionId: botIdString }).strict(),
  z.object({ kind: z.literal("thread.archive"), botId: botIdString, threadId: botIdString }).strict(),
  z.object({ kind: z.literal("thread.dispatch"), botId: botIdString, task: z.string().trim().min(1).max(50_000), threadId: botIdString.nullish(), title: z.string().max(200).nullish() }).strict(),
  z.object({ kind: z.literal("feishu.test"), botId: botIdString.nullish(), domain: feishuDomainSchema.default("feishu"), appId: z.string().trim().min(1).max(160), appSecret: z.string().max(512).nullish() }).strict(),
  z.object({ kind: z.literal("feishu.reconnect"), botId: botIdString }).strict(),
  z.object({ kind: z.literal("feishu.access.update"), botId: botIdString, accessPolicy: feishuAccessPolicySchema, adminUsers: z.array(botFeishuAdminSchema).max(50).default([]) }).strict(),
  z.object({ kind: z.literal("memory.read"), botId: botIdString }).strict(),
  z.object({ kind: z.literal("memory.write"), botId: botIdString, content: z.string().max(200_000) }).strict(),
  z.object({ kind: z.literal("memory.list"), botId: botIdString }).strict(),
  z.object({ kind: z.literal("memory.entry.read"), botId: botIdString, key: z.string().min(1).max(300) }).strict(),
  z.object({ kind: z.literal("memory.entry.write"), botId: botIdString, key: z.string().min(1).max(300), content: z.string().max(200_000), label: z.string().max(200).nullish(), chatId: z.string().max(160).nullish(), chatName: z.string().max(200).nullish(), userId: z.string().max(160).nullish(), userName: z.string().max(200).nullish() }).strict(),
  z.object({ kind: z.literal("memory.entry.delete"), botId: botIdString, key: z.string().min(1).max(300) }).strict(),
  z.object({ kind: z.literal("thread.ensure_primary"), botId: botIdString }).strict(),
  z.object({ kind: z.literal("thread.mark_read"), botId: botIdString, threadId: botIdString }).strict(),
  z.object({ kind: z.literal("task.create"), botId: botIdString, input: botTaskInputSchema }).strict(),
  z.object({ kind: z.literal("task.update"), botId: botIdString, taskId: botIdString, input: botTaskUpdateInputSchema }).strict(),
  z.object({ kind: z.literal("task.pause"), botId: botIdString, taskId: botIdString }).strict(),
  z.object({ kind: z.literal("task.resume"), botId: botIdString, taskId: botIdString }).strict(),
  z.object({ kind: z.literal("task.delete"), botId: botIdString, taskId: botIdString }).strict(),
  z.object({ kind: z.literal("task.run"), botId: botIdString, taskId: botIdString }).strict(),
  z.object({ kind: z.literal("notices.ack"), botId: botIdString, noticeId: botIdString.nullish() }).strict(),
  z.object({ kind: z.literal("memory.item.add"), botId: botIdString, category: botMemoryCategorySchema, content: z.string().trim().min(1).max(500), scope: botMemoryScopeSchema.nullish(), pinned: z.boolean().nullish(), source: botMemorySourceSchema.nullish() }).strict(),
  z.object({ kind: z.literal("memory.item.update"), botId: botIdString, itemId: botIdString, category: botMemoryCategorySchema.nullish(), content: z.string().trim().min(1).max(500).nullish(), pinned: z.boolean().nullish() }).strict(),
  z.object({ kind: z.literal("memory.item.delete"), botId: botIdString, itemId: botIdString }).strict(),
  z.object({ kind: z.literal("memory.item.restore"), botId: botIdString, itemId: botIdString }).strict(),
]);

const botThreadSchema = z.object({
  id: z.string(),
  botId: z.string(),
  sessionId: z.string(),
  title: z.string(),
  channel: botThreadChannelSchema,
  isPrimary: z.boolean(),
  unreadCount: z.number(),
}).passthrough();

const botTaskSchema = z.object({
  id: z.string(),
  botId: z.string(),
  name: z.string(),
  prompt: z.string(),
  kind: botTaskKindSchema,
  status: botTaskStatusSchema,
}).passthrough();

const botMemoryItemSchema = z.object({
  id: z.string(),
  category: botMemoryCategorySchema,
  content: z.string(),
  scope: botMemoryScopeSchema,
  pinned: z.boolean(),
  source: botMemorySourceSchema,
  archived: z.boolean(),
}).passthrough();

const publicBotFeishuConfigSchema = z.object({
  enabled: z.boolean(),
  domain: feishuDomainSchema,
  appId: z.string(),
  hasAppSecret: z.boolean(),
  groupTrigger: feishuGroupTriggerSchema,
  streamingCard: z.boolean(),
  accessPolicy: feishuAccessPolicySchema,
  adminUsers: z.array(botFeishuAdminSchema),
}).passthrough();

const botFeishuRuntimeStatusSchema = z.object({
  state: feishuConnectionStateSchema,
  recentSenders: z.array(z.object({
    openId: z.string(),
    denied: z.boolean(),
    lastSeenAt: z.number(),
  }).passthrough()),
}).passthrough();

export const PublicBotSchema = z.object({
  id: z.string(),
  kind: botKindSchema,
  name: z.string(),
  avatar: z.string(),
  description: z.string(),
  systemPrompt: z.string(),
  agent: AgentKindSchema,
  workspace: z.string(),
  allowCrossWorkspace: z.boolean(),
  autoMemory: z.boolean(),
  proactiveNotifications: z.boolean(),
  feishu: publicBotFeishuConfigSchema,
  feishuStatus: botFeishuRuntimeStatusSchema,
  threads: z.array(botThreadSchema),
  tasks: z.array(botTaskSchema),
  memoryItems: z.array(botMemoryItemSchema),
}).passthrough();

export const C2SBotActionSchema = z.object({
  type: z.literal("bot.action"),
  requestId: z.string().min(1).max(100),
  action: BotActionSchema,
}).strict();

export const S2CBotResultSchema = z.object({
  type: z.literal("bot.result"),
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
  bot: PublicBotSchema.nullish(),
  bots: z.array(PublicBotSchema).nullish(),
  thread: botThreadSchema.nullish(),
  sessionId: z.string().nullish(),
  probe: z.object({ ok: z.boolean(), wsReady: z.boolean(), message: z.string() }).passthrough().nullish(),
  memory: z.object({ botId: z.string(), key: z.string(), content: z.string() }).passthrough().nullish(),
  memories: z.array(z.object({ key: z.string(), scope: botMemoryScopeSchema, label: z.string() }).passthrough()).nullish(),
  task: botTaskSchema.nullish(),
  tasks: z.array(botTaskSchema).nullish(),
  memoryItem: botMemoryItemSchema.nullish(),
  memoryItems: z.array(botMemoryItemSchema).nullish(),
  error: AgentAccountFeatureErrorSchema.nullish(),
}).passthrough();

export const S2CBotsChangedSchema = z.object({
  type: z.literal("bots.changed"),
  bots: z.array(PublicBotSchema),
}).passthrough();

export type ModelSource = z.infer<typeof ModelSourceSchema>;
export type ModelSourceRoute = z.infer<typeof ModelSourceRouteSchema>;
export type ModelSourceAction = z.infer<typeof ModelSourceActionSchema>;
export type ModelSourceBinding = z.infer<typeof ModelSourceBindingSchema>;
export type ModelSourceMigration = z.infer<typeof ModelSourceMigrationSchema>;
export type C2SModelSourceAction = z.infer<typeof C2SModelSourceActionSchema>;
export type S2CModelSourceResult = z.infer<typeof S2CModelSourceResultSchema>;

export const C2SAgentAccountRenameSchema = z.object({
  type: z.literal("agent.account.rename"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
  name: z.string().trim().min(1).max(80),
});

export const C2SAgentAccountSetDefaultSchema = z.object({
  type: z.literal("agent.account.default"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
});

/** 登录由官方 CLI 在 PTY 中完成。Claude managed account 会生成待导入的隔离令牌。 */
export const C2SAgentAccountLoginSchema = z.object({
  type: z.literal("agent.account.login"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
  cols,
  rows,
});

/**
 * 为 managed Claude account 写入独立凭据。消息只走已配对的加密通道，
 * daemon 收到后写入系统安全存储，不会回显或放进账号元数据。
 */
export const C2SAgentAccountCredentialSetSchema = z.object({
  type: z.literal("agent.account.credential.set"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
  credentialKind: AgentCredentialKindSchema,
  credential: z.string().trim().min(20).max(8192),
});

export const C2SAgentAccountLogoutSchema = z.object({
  type: z.literal("agent.account.logout"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
});

export const C2SAgentAccountDeleteSchema = z.object({
  type: z.literal("agent.account.delete"),
  requestId: z.string().min(1).max(100),
  accountId: z.string().min(1).max(100),
});

/**
 * 消息附件(目前只有图片)。
 *
 * mime 限定在 Claude 接受的四种 —— iOS 相册常给 HEIC,客户端必须先转,
 * 与其让 daemon 收下再拒,不如在协议层就说清楚。
 * 单张 6MB(base64 后约 8MB),够一张压过的照片,又不至于让一条 WS 消息失控。
 */
export const AttachmentSchema = z.object({
  mimeType: z.enum(["image/jpeg", "image/png", "image/gif", "image/webp"]),
  dataB64: z.string().max(8 * 1024 * 1024),
  name: z.string().max(200).optional(),
});

/** 聊天历史里只保存附件索引；原图按需从 daemon 读取，避免快照暴涨。 */
export const AgentUserAttachmentSchema = z.object({
  id: z.string().regex(/^[A-Za-z0-9._-]+$/).min(1).max(200),
  mimeType: z.enum(["image/jpeg", "image/png", "image/gif", "image/webp"]),
  name: z.string().max(200).optional(),
});

/**
 * 结构化轨:发送一条用户消息。
 *
 * text 不再要求非空 —— 只发一张报错截图是完全合理的。但"既没字也没图"
 * 依然无意义,所以约束从"文本非空"改成"至少得有点内容"。
 */
export const C2SChatSendSchema = z.object({
  type: z.literal("chat.send"),
  requestId: z.string().max(100).optional(),
  sid,
  text: z.string(),
  attachments: z.array(AttachmentSchema).max(6).optional(),
  /** queue 排到队尾；steer 尝试引导当前轮，不能引导时排到队首。 */
  delivery: ChatDeliverySchema.optional(),
});

export const C2SChatQueueRemoveSchema = z.object({
  type: z.literal("chat.queue.remove"),
  sid,
  queueId: z.string().min(1),
});

export const C2SChatQueueGuideSchema = z.object({
  type: z.literal("chat.queue.guide"),
  sid,
  queueId: z.string().min(1),
});

export const C2SChatCompleteSchema = z.object({
  type: z.literal("chat.complete"),
  sid,
  requestId: z.string().min(1).max(100),
  kind: ChatSuggestionKindSchema,
  query: z.string().max(300),
});

export const C2SAgentModelsGetSchema = z.object({
  type: z.literal("agent.models.get"),
  sid,
  requestId: z.string().min(1).max(100),
});

/** 会话尚未创建时，按 Agent 与隔离账号读取实时模型目录。 */
export const C2SLaunchModelsGetSchema = z.object({
  type: z.literal("launch.models.get"),
  requestId: z.string().min(1).max(100),
  agent: z.enum(["claude", "codex", "deepseek", "opencode", "pi", "agy"]),
  accountId: z.string().min(1).max(100).optional(),
});

export const C2SAgentModelSetSchema = z.object({
  type: z.literal("agent.model.set"),
  sid,
  requestId: z.string().min(1).max(100),
  model: z.string().min(1).max(300),
  effort: z.string().min(1).max(100).optional(),
});

export const C2SAgentModesGetSchema = z.object({
  type: z.literal("agent.modes.get"),
  sid,
  requestId: z.string().min(1).max(100),
});

export const C2SAgentModeSetSchema = z.object({
  type: z.literal("agent.mode.set"),
  sid,
  requestId: z.string().min(1).max(100),
  mode: z.string().min(1).max(100),
});

export const C2SAgentCompactSchema = z.object({
  type: z.literal("agent.compact"),
  sid,
  requestId: z.string().min(1).max(100),
});

/** 按需拉取某次工具调用的完整输出(卡片展开时) */
export const C2SToolOutputGetSchema = z.object({
  type: z.literal("tool.output.get"),
  sid,
  callId: z.string().min(1),
});

/** 已发送图片仅在用户滚回该消息时分块取回，不参与 chat.snapshot。 */
export const C2SChatAttachmentGetSchema = z.object({
  type: z.literal("chat.attachment.get"),
  sid,
  msgId: z.string().min(1).max(500),
  attachmentId: z.string().regex(/^[A-Za-z0-9._-]+$/).min(1).max(200),
  offset: z.number().int().nonnegative(),
  length: z.number().int().min(1).max(1024 * 1024),
  requestId: z.string().min(1).max(100),
});

export const C2SSessionHistorySchema = z.object({ type: z.literal("session.history"), requestId: z.string().min(1).max(100), cursor: z.string().max(4096).optional() });
export const S2CSessionHistorySchema = z.object({ type: z.literal("session.history.result"), requestId: z.string().min(1).max(100), sessions: z.array(SessionInfoSchema).max(100), nextCursor: z.string().optional() });

export const C2SSessionLifecycleSchema = z.object({
  type: z.enum(["session.archive", "session.resume", "session.native-candidates"]),
  sid,
  requestId: z.string().min(1).max(100),
  nativeId: z.string().uuid().optional(),
  query: z.string().max(300).optional(),
});

export const S2CSessionLifecycleResultSchema = z.object({
  type: z.literal("session.lifecycle.result"),
  sid,
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
  session: SessionInfoSchema.optional(),
  conversations: z.array(ResumableConversationSchema).optional(),
  error: z.string().optional(),
  code: z.string().optional(),
});

export const C2SSessionForkSchema = z.object({
  type: z.literal("session.fork"),
  sid,
  requestId: z.string().min(1).max(100),
});

export const S2CSessionForkResultSchema = z.object({
  type: z.literal("session.fork.result"),
  sid,
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
  session: SessionInfoSchema.optional(),
  error: z.string().optional(),
  code: z.string().optional(),
});

export const C2SSessionDetachSchema = z.object({ type: z.literal("session.detach"), sid });

export const C2SSessionAttachSchema = z.object({
  type: z.literal("session.attach"),
  sid,
  /** 客户端已收到的最后 seq;省略表示要全量快照 */
  lastSeq: seq.optional(),
  preferSnapshot: z.boolean().optional(),
  /** terminal.resume.v1：仍保有 lastSeq 的终端画面和解析状态，允许用连续的短增量恢复。 */
  resume: z.boolean().optional(),
  tailEvents: z.number().int().min(1).max(512).optional(),
  /** 启用紧凑下行编码（去除 snapshot/output 中重复的 ansi 与 dataB64 双份字段）。 */
  compact: z.boolean().optional(),
});

export const C2STermInputSchema = z.object({
  type: z.literal("term.input"),
  sid,
  dataB64: z.string().min(1),
});

export const C2SPushRegisterSchema = z.object({
  type: z.literal("push.register"),
  requestId: z.string().min(1).max(100),
  disabled: z.boolean().optional(),
  token: z.string().regex(/^[0-9a-fA-F]{64,400}$/).optional(),
  keyId: z.string().uuid().optional(),
  key: z.string().length(44).optional(),
  sandbox: z.boolean().optional(),
});
export const C2SPushRespondSchema = z.object({
  type: z.literal("push.respond"),
  requestId: z.string().min(1).max(100),
  sid,
  reqId: z.string().min(1),
  stamp: z.number().int().positive(),
  reply: z.enum(["once", "reject"]),
});
export const S2CPushResultSchema = z.object({
  type: z.literal("push.result"),
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
});

const sizeAction = z.enum(["take", "fit", "renew", "release"]);
export const C2STermSizeSchema = z.object({
  type: z.literal("term.size"),
  sid,
  action: sizeAction,
  cols: cols.optional(),
  rows: rows.optional(),
});

export const S2CTermSizeStateSchema = z.object({
  type: z.literal("term.size.state"),
  sid,
  action: sizeAction,
  owned: z.boolean(),
  error: z.string().optional(),
});

export const C2STermResizeSchema = z.object({
  type: z.literal("term.resize"),
  sid,
  cols,
  rows,
});

export const C2STermAckSchema = z.object({
  type: z.literal("term.ack"),
  sid,
  seq,
  bulkThrough: seq.optional(),
});

export const PermissionReplySchema = z.enum(["once", "always", "reject"]);

export const C2SPermissionRespondSchema = z.object({
  type: z.literal("permission.respond"),
  sid,
  reqId: z.string().min(1),
  reply: PermissionReplySchema,
});

/** 通用问题回答；values 同时覆盖单选、多选与自由输入。 */
export const AgentQuestionAnswerSchema = z.object({
  questionId: z.string().min(1).max(300),
  values: z.array(z.string().max(10000)).max(20),
});

export const C2SQuestionRespondSchema = z.object({
  type: z.literal("question.respond"),
  sid,
  reqId: z.string().min(1),
  answers: z.array(AgentQuestionAnswerSchema).max(4),
  cancelled: z.boolean().optional(),
});

export const C2SSubagentSendSchema = z.object({
  type: z.literal("subagent.send"),
  sid,
  subagentId: z.string().min(1).max(500),
  text: z.string().min(1).max(100000),
});

/** 按需读取子 Agent 的原生完整过程，不把它塞进父会话 attach 快照。 */
export const C2SSubagentHistoryGetSchema = z.object({
  type: z.literal("subagent.history.get"),
  sid,
  subagentId: z.string().min(1).max(500),
  requestId: z.string().min(1).max(100),
});

/** 会话中途改审批策略 */
export const C2SApprovalPolicySetSchema = z.object({
  type: z.literal("approval.policy.set"),
  sid,
  policy: ApprovalPolicySchema,
});

export const C2SSessionInterruptSchema = z.object({
  type: z.literal("session.interrupt"),
  sid,
});

export const C2SSessionKillSchema = z.object({
  type: z.literal("session.kill"),
  sid,
});

// ---------------------------------------------------------------- 文件操作
//
// 全部路径都相对于会话的 cwd,由 daemon 侧解析并强制约束在该根之下。
// 客户端永远不发绝对路径 —— 那等于把"能访问哪里"的判断交给客户端,
// 而客户端是不可信的一侧。

/** 相对路径;拒绝绝对路径与 ".." 段(daemon 会再校验一次,这里只是早失败) */
const relPath = z
  .string()
  .max(4096)
  .refine((p) => !p.startsWith("/") && !p.split("/").includes(".."), {
    message: "path must be relative and must not contain '..'",
  });

/** The daemon derives the directory from this session; no arbitrary client path is accepted. */
export const C2SWorkspaceSummarySchema = z.object({
  type: z.literal("workspace.summary"),
  sid,
  requestId: z.string().min(1).max(100),
});

/**
 * 新建会话前浏览工作目录。
 *
 * 路径始终相对于 daemon 用户的 home;这让手机能做目录选择器,又不会把
 * "列整个文件系统"变成一条绕过 allowShell 的隐形后门。外部路径仍可手输。
 */
export const C2SWorkspaceListSchema = z.object({
  type: z.literal("workspace.list"),
  /** "" 表示用户 home */
  path: relPath,
  /** 新版 Windows daemon 支持“此电脑”与盘符根；省略时保持旧版 home 语义。 */
  root: z.union([
    z.literal("home"),
    z.literal("computer"),
    z.string().regex(/^[A-Za-z]:$/),
  ]).optional(),
  /** 在当前目录创建一个直接子目录，并返回刷新后的目录列表。 */
  mkdir: z.string()
    .min(1)
    .max(255)
    .refine((name) => name !== "." && name !== ".." && !/[<>:"/\\|?*\0]/.test(name), {
      message: "invalid directory name",
    })
    .optional(),
});

/** 列目录 */
export const C2SFsListSchema = z.object({
  type: z.literal("fs.list"),
  sid,
  /** "" 表示会话根目录 */
  path: relPath,
});

/** 读文件(用于编辑;超过上限会被截断并置 truncated) */
export const C2SFsReadSchema = z.object({
  type: z.literal("fs.read"),
  sid,
  path: relPath,
});

/** 写回文件(编辑保存) */
export const C2SFsWriteSchema = z.object({
  type: z.literal("fs.write"),
  sid,
  path: relPath,
  contentB64: z.string(),
});

/** 分块下载:任意文件(含二进制)按 offset/length 取 */
export const C2SFsGetSchema = z.object({
  type: z.literal("fs.get"),
  sid,
  path: relPath,
  offset: z.number().int().nonnegative(),
  length: z.number().int().min(1).max(1024 * 1024),
});

/** 分块上传;offset 为 0 时截断重建,final 时收尾 */
export const C2SFsPutSchema = z.object({
  type: z.literal("fs.put"),
  sid,
  path: relPath,
  offset: z.number().int().nonnegative(),
  dataB64: z.string(),
  final: z.boolean(),
});

/** 新建目录(父目录须已存在) */
export const C2SFsMkdirSchema = z.object({
  type: z.literal("fs.mkdir"),
  sid,
  path: relPath,
});

/** 删除文件或空目录。非空目录不递归删 —— 手机上误触代价太大 */
export const C2SFsRemoveSchema = z.object({
  type: z.literal("fs.remove"),
  sid,
  path: relPath,
});

/** 重命名 / 移动;两端都必须在会话根内 */
export const C2SFsRenameSchema = z.object({
  type: z.literal("fs.rename"),
  sid,
  path: relPath,
  to: relPath,
});

// ---------------------------------------------------------------- git
//
// 只暴露固定的几种操作,不接受客户端传任意 git 参数 —— 那等于开一个命令执行口子。

export const C2SGitStatusSchema = z.object({ type: z.literal("git.status"), sid });

export const C2SGitDiffSchema = z.object({
  type: z.literal("git.diff"),
  sid,
  path: relPath,
  /** true = 看暂存区与 HEAD 的差异 */
  staged: z.boolean(),
});

export const C2SGitStageSchema = z.object({
  type: z.literal("git.stage"),
  sid,
  paths: z.array(relPath).min(1).max(500),
  /** true = 取消暂存 */
  unstage: z.boolean(),
});

export const C2SGitDiscardSchema = z.object({
  type: z.literal("git.discard"),
  sid,
  path: relPath,
});

export const C2SGitCommitSchema = z.object({
  type: z.literal("git.commit"),
  sid,
  message: z.string().min(1).max(10000),
});

/**
 * 取用量与限流。
 *
 * sid 可省略:套餐限流是【账号级】的,五小时窗口在所有会话之间共享,
 * 所以主机页也该看得到。省略时由 daemon 挑一个结构化会话去问。
 */
export const C2SUsageGetSchema = z.object({
  type: z.literal("usage.get"),
  sid: sid.optional(),
});

// ---------------------------------------------------------------- 编排
//
// 编排状态由 daemon 落盘；手机只拿快照，不在客户端复制一套状态机。轮询快照
// 让 iOS 后台恢复、Android 进程回收后都能重新得到完整状态，而不是依赖脆弱的增量。

export const OrchestrationAutomationSchema = z.object({
  state: z.enum(["running", "paused", "completed"]),
  agent: AgentKindSchema,
  accountId: z.string().min(1).max(100).optional(),
  approvalPolicy: ApprovalPolicySchema,
  workspace: z.enum(["run", "current"]),
  cwd: z.string().min(1).max(20_000),
  workspacePath: z.string().min(1).max(20_000),
  branch: z.string().min(1).max(2_000).nullable(),
  startedAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
  lastError: z.string().max(20_000).nullable(),
});

export const OrchestrationRunSchema = z.object({
  id: z.string().min(1).max(200),
  objective: z.string().min(1).max(20_000),
  status: z.enum(["active", "completed", "abandoned"]),
  coordinatorSessionId: sid.nullable(),
  /** 只在任务图结构变化时递增；旧快照省略时按 0 处理。 */
  graphRevision: z.number().int().nonnegative().optional(),
  /** 静态 DAG 自动执行；旧 daemon/快照可省略。 */
  automation: OrchestrationAutomationSchema.nullable().optional(),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
});

export const OrchestrationTaskSchema = z.object({
  id: z.string().min(1).max(200),
  runId: z.string().min(1).max(200),
  title: z.string().min(1).max(2_000),
  spec: z.string().max(20_000),
  /** 显式 Skill 名称；旧 daemon/快照可省略。 */
  skills: z.array(z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]*$/)).max(5).optional(),
  deps: z.array(z.string().min(1).max(200)).max(100),
  parentId: z.string().min(1).max(200).nullable(),
  status: z.enum(["pending", "dispatched", "blocked", "done", "failed", "cancelled"]),
  result: z.string().max(20_000).nullable(),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
});

export const OrchestrationDispatchSchema = z.object({
  id: z.string().min(1).max(200),
  runId: z.string().min(1).max(200),
  taskId: z.string().min(1).max(200),
  sessionId: sid,
  worktreePath: z.string().max(20_000).nullable(),
  /** 派发时解析并冻结的实际 Skill provenance；旧 Dispatch 可省略。 */
  skills: z.array(z.object({
    name: z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]*$/),
    path: z.string().min(1).max(20_000),
    sha256: z.string().regex(/^[0-9a-f]{64}$/),
  })).max(5).optional(),
  state: z.enum(["starting", "running", "succeeded", "failed", "abandoned"]),
  startedAt: z.number().int().nonnegative(),
  settledAt: z.number().int().nonnegative().nullable(),
  outcome: z.string().max(20_000).nullable(),
});

/** 独立于 Run/Dispatch 历史的持久工作树资产；Run 删除后仍会出现在快照中。 */
export const OrchestrationWorktreeInspectionSchema = z.object({
  state: z.enum(["missing", "dirty", "unmerged", "equivalent", "safe_to_clean", "unknown"]),
  targetRef: z.string().min(1).max(2_000),
  checkedAt: z.number().int().nonnegative(),
  pathExists: z.boolean(),
  registered: z.boolean().nullable(),
  dirty: z.boolean().nullable(),
  branch: z.string().min(1).max(2_000).nullable(),
  aheadCommitCount: z.number().int().nonnegative().nullable(),
  equivalentCommitCount: z.number().int().nonnegative().nullable(),
  message: z.string().max(20_000).nullable(),
});

export const OrchestrationWorktreeAssetSchema = z.object({
  id: z.string().min(1).max(200),
  kind: z.enum(["run", "worker"]),
  runId: z.string().min(1).max(200),
  taskId: z.string().min(1).max(200).nullable(),
  dispatchId: z.string().min(1).max(200).nullable(),
  repo: z.string().min(1).max(20_000),
  path: z.string().min(1).max(20_000),
  branch: z.string().min(1).max(2_000).nullable(),
  state: z.enum([
    "active",
    "preserved",
    "missing",
    "dirty",
    "unmerged",
    "equivalent",
    "safe_to_clean",
    "cleaned",
    "unknown",
  ]),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
  runDeletedAt: z.number().int().nonnegative().nullable(),
  lastInspection: OrchestrationWorktreeInspectionSchema.nullable(),
  cleanup: z.object({
    removedAt: z.number().int().nonnegative(),
    branchDeleted: z.boolean(),
    warning: z.string().max(20_000).nullable(),
  }).nullable(),
  legacy: z.boolean(),
  lastError: z.string().max(20_000).nullable(),
});

export const OrchestrationGateSchema = z.object({
  id: z.string().min(1).max(200),
  runId: z.string().min(1).max(200),
  taskId: z.string().min(1).max(200).nullable(),
  question: z.string().min(1).max(20_000),
  options: z.array(z.string().min(1).max(2_000)).max(20),
  status: z.enum(["pending", "resolved", "cancelled"]),
  decision: z.string().max(20_000).nullable(),
  createdAt: z.number().int().nonnegative(),
  resolvedAt: z.number().int().nonnegative().nullable(),
});

function runtimeRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

const RuntimeOperationSchema = z.custom<OperationView>((value) => runtimeRecord(value) &&
  typeof value["operationId"] === "string" && typeof value["state"] === "string" &&
  typeof value["effectState"] === "string" && Number.isSafeInteger(value["revision"]));
const RuntimeExecutionSchema = z.custom<ExecutionRecord>((value) => runtimeRecord(value) &&
  runtimeRecord(value["identity"]) && typeof value["identity"]["attemptId"] === "string" &&
  typeof value["identity"]["taskId"] === "string" && Number.isSafeInteger(value["identity"]["executionEpoch"]) &&
  typeof value["state"] === "string" && typeof value["resultState"] === "string");
const RuntimeErrorSchema = z.custom<ErrorBody>((value) => runtimeRecord(value) &&
  typeof value["code"] === "string" && typeof value["message"] === "string");

export const C2SOrchestrationOperationGetSchema = z.object({
  type: z.literal("orchestration.operation.get"),
  requestId: z.string().min(1).max(200),
  operationId: z.string().min(1).max(128),
});
export const C2SOrchestrationExecutionGetSchema = z.object({
  type: z.literal("orchestration.execution.get"),
  requestId: z.string().min(1).max(200),
  attemptId: z.string().min(1).max(128),
});
export const S2COrchestrationOperationResultSchema = z.object({
  type: z.literal("orchestration.operation.result"),
  requestId: z.string().min(1).max(200),
  operation: RuntimeOperationSchema.optional(),
  error: RuntimeErrorSchema.optional(),
});
export const S2COrchestrationExecutionResultSchema = z.object({
  type: z.literal("orchestration.execution.result"),
  requestId: z.string().min(1).max(200),
  execution: RuntimeExecutionSchema.optional(),
  error: RuntimeErrorSchema.optional(),
});

export const OrchestrationSnapshotSchema = z.object({
  executions: z.array(RuntimeExecutionSchema).max(5_000).optional(),
  operations: z.array(RuntimeOperationSchema).max(5_000).optional(),
  executionsTruncated: z.boolean().optional(),
  operationsTruncated: z.boolean().optional(),
  runs: z.array(OrchestrationRunSchema).max(500),
  tasks: z.array(OrchestrationTaskSchema).max(5_000),
  dispatches: z.array(OrchestrationDispatchSchema).max(5_000),
  gates: z.array(OrchestrationGateSchema).max(1_000),
  /** v2+ 才有；可选保证旧 daemon 的快照仍能被新客户端读取。 */
  worktreeAssets: z.array(OrchestrationWorktreeAssetSchema).max(5_000).optional(),
});

export const C2SOrchestrationSnapshotSchema = z.object({
  type: z.literal("orchestration.snapshot"),
});

/** Gate 是人类的决策点；手机客户端可直接作答，不需要假装成 coordinator。 */
export const C2SOrchestrationGateResolveSchema = z.object({
  type: z.literal("orchestration.gate.resolve"),
  gateId: z.string().min(1).max(200),
  decision: z.string().trim().min(1).max(20_000),
});

/** 人工编排创建的 Run 没有 agent coordinator，由已授权的人直接维护任务图。 */
export const C2SOrchestrationRunCreateSchema = z.object({
  type: z.literal("orchestration.run.create"),
  objective: z.string().trim().min(1).max(20_000),
  operationId: z.string().min(1).max(200).optional(),
});

export const C2SOrchestrationRunCompleteSchema = z.object({
  type: z.literal("orchestration.run.complete"),
  runId: z.string().min(1).max(200),
  /** Explicit coordinator opt-in for audited graphs with terminal failed history. */
  allowFailedTasks: z.boolean().optional(),
  operationId: z.string().min(1).max(200),
});

export const C2SOrchestrationRunAbandonSchema = z.object({
  type: z.literal("orchestration.run.abandon"),
  runId: z.string().min(1).max(200),
  operationId: z.string().min(1).max(200),
});

export const C2SOrchestrationRunDeleteSchema = z.object({
  type: z.literal("orchestration.run.delete"),
  runId: z.string().min(1).max(200),
  operationId: z.string().min(1).max(200),
  force: z.boolean().optional(),
});

export const C2SOrchestrationTaskCreateSchema = z.object({
  type: z.literal("orchestration.task.create"),
  runId: z.string().min(1).max(200),
  title: z.string().trim().min(1).max(2_000),
  spec: z.string().trim().min(1).max(20_000),
  skills: z.array(z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]*$/)).max(5).optional(),
  deps: z.array(z.string().min(1).max(200)).max(100).optional(),
  parentId: z.string().min(1).max(200).optional(),
  operationId: z.string().min(1).max(200).optional(),
});

export const C2SOrchestrationTaskCancelSchema = z.object({
  type: z.literal("orchestration.task.cancel"),
  taskId: z.string().min(1).max(200),
  reason: z.string().trim().min(1).max(20_000).optional(),
  operationId: z.string().min(1).max(200),
});

export const C2SOrchestrationTaskRetrySchema = z.object({
  type: z.literal("orchestration.task.retry"),
  taskId: z.string().min(1).max(200),
  operationId: z.string().min(1).max(200),
});

export const C2SOrchestrationWorkerStartSchema = z.object({
  type: z.literal("orchestration.worker.start"),
  taskId: z.string().min(1).max(200),
  agent: AgentKindSchema,
  accountId: z.string().min(1).max(100).optional(),
  worktree: z.enum(["new", "none"]),
  cwd: z.string().trim().min(1).max(20_000),
  kind: SessionKindSchema.optional(),
  approvalPolicy: ApprovalPolicySchema.optional(),
  /** 省略时沿用 Task.skills；提供时仅覆盖本次 Dispatch。 */
  skills: z.array(z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]*$/)).max(5).optional(),
  operationId: z.string().min(1).max(200).optional(),
});

export const C2SOrchestrationWorkerStopSchema = z.object({
  type: z.literal("orchestration.worker.stop"),
  taskId: z.string().min(1).max(200),
  reason: z.string().trim().min(1).max(20_000).optional(),
  /** failed = genuine worker failure; cancelled = intentionally superseded work. */
  finalStatus: z.enum(["failed", "cancelled"]).optional(),
  operationId: z.string().min(1).max(200),
});

/** 可视化编辑器里的临时节点；依赖引用同一提交内的 clientId。 */
export const OrchestrationGraphNodeInputSchema = z.object({
  clientId: z.string().min(1).max(200),
  title: z.string().trim().min(1).max(2_000),
  spec: z.string().trim().min(1).max(20_000),
  skills: z.array(z.string().regex(/^[A-Za-z0-9][A-Za-z0-9._:-]*$/)).max(5).optional(),
  deps: z.array(z.string().min(1).max(200)).max(100),
  parentId: z.string().min(1).max(200).nullable().optional(),
});

/** 一次创建 Run 与完整初始 DAG；任一节点无效时整次提交都不落盘。 */
export const C2SOrchestrationGraphCreateSchema = z.object({
  type: z.literal("orchestration.graph.create"),
  operationId: z.string().min(1).max(200),
  objective: z.string().trim().min(1).max(20_000),
  nodes: z.array(OrchestrationGraphNodeInputSchema).min(1).max(200),
});

/** 在指定 revision 上原子新增或编辑 pending 节点。 */
export const C2SOrchestrationGraphApplySchema = z.object({
  type: z.literal("orchestration.graph.apply"),
  operationId: z.string().min(1).max(200),
  runId: z.string().min(1).max(200),
  baseRevision: z.number().int().nonnegative(),
  nodes: z.array(OrchestrationGraphNodeInputSchema).max(200),
  deleteTaskIds: z.array(z.string().min(1).max(200)).max(200).optional(),
});

/** 一次启动或恢复静态 DAG；v1 用整张 Run 共用的工作区安全串行推进。 */
export const C2SOrchestrationAutomationStartSchema = z.object({
  type: z.literal("orchestration.automation.start"),
  operationId: z.string().min(1).max(200),
  runId: z.string().min(1).max(200),
  agent: AgentKindSchema,
  accountId: z.string().min(1).max(100).optional(),
  approvalPolicy: ApprovalPolicySchema,
  workspace: z.enum(["run", "current"]),
  cwd: z.string().trim().min(1).max(20_000),
});

/** 暂停只阻止后续派发；当前 worker 仍可显式交付，避免强杀丢工作。 */
export const C2SOrchestrationAutomationPauseSchema = z.object({
  type: z.literal("orchestration.automation.pause"),
  operationId: z.string().min(1).max(200),
  runId: z.string().min(1).max(200),
});

/** 只读检查会把最新安全结论写回资产快照，但不会修改 Git 工作树。 */
export const C2SOrchestrationWorktreeInspectSchema = z.object({
  type: z.literal("orchestration.worktree.inspect"),
  assetId: z.string().min(1).max(200),
  targetRef: z.string().trim().min(1).max(2_000).optional(),
});

/** cleanup 必须明确 confirm；默认保留分支，deleteBranch 另需显式选择。 */
export const C2SOrchestrationWorktreeCleanupSchema = z.object({
  type: z.literal("orchestration.worktree.cleanup"),
  operationId: z.string().min(1).max(200),
  assetId: z.string().min(1).max(200),
  targetRef: z.string().trim().min(1).max(2_000).optional(),
  confirm: z.literal(true),
  deleteBranch: z.boolean().optional(),
});

export const ScheduledAgentTaskSchema = z.object({
  version: z.literal(1),
  id: z.string().min(1).max(100),
  kind: z.enum(["cron", "heartbeat"]),
  name: z.string().min(1).max(500),
  prompt: z.string().min(1).max(200_000),
  status: z.enum(["ENABLED", "PAUSED"]),
  rrule: z.string().min(1).max(500),
  agent: AgentKindSchema,
  approvalPolicy: ApprovalPolicySchema,
  cwd: z.string().min(1).max(20_000),
  cwds: z.array(z.string().min(1).max(20_000)).max(20),
  accountId: z.string().min(1).max(100).optional(),
  model: z.string().min(1).max(300).optional(),
  reasoningEffort: z.string().min(1).max(100).optional(),
  mode: z.enum(["default", "plan"]).optional(),
  targetThreadId: z.string().min(1).max(500).optional(),
  lastSessionId: z.string().min(1).max(200).optional(),
  lastRunAt: z.number().int().nonnegative().optional(),
  nextRunAt: z.number().int().nonnegative(),
  lastError: z.string().max(2_000).optional(),
  createdAt: z.number().int().nonnegative(),
  updatedAt: z.number().int().nonnegative(),
});

export const C2SScheduleListSchema = z.object({
  type: z.literal("schedule.list"),
  requestId: z.string().min(1).max(100).optional(),
});

export const C2SScheduleCreateSchema = z.object({
  type: z.literal("schedule.create"),
  requestId: z.string().min(1).max(100).optional(),
  operationId: z.string().min(1).max(200).optional(),
  id: z.string().min(1).max(100).optional(),
  kind: z.enum(["cron", "heartbeat"]).optional(),
  name: z.string().trim().min(1).max(500),
  prompt: z.string().trim().min(1).max(200_000),
  rrule: z.string().trim().min(1).max(500),
  status: z.enum(["ENABLED", "PAUSED"]).optional(),
  agent: AgentKindSchema.optional(),
  approvalPolicy: ApprovalPolicySchema.optional(),
  cwd: z.string().trim().min(1).max(20_000).optional(),
  cwds: z.array(z.string().trim().min(1).max(20_000)).max(20).optional(),
  accountId: z.string().min(1).max(100).optional(),
  model: z.string().min(1).max(300).optional(),
  reasoningEffort: z.string().min(1).max(100).optional(),
  mode: z.enum(["default", "plan"]).optional(),
  targetThreadId: z.string().min(1).max(500).optional(),
});

export const C2SScheduleUpdateSchema = z.object({
  type: z.literal("schedule.update"),
  requestId: z.string().min(1).max(100).optional(),
  operationId: z.string().min(1).max(200).optional(),
  id: z.string().min(1).max(100),
  kind: z.enum(["cron", "heartbeat"]).optional(),
  name: z.string().trim().min(1).max(500).optional(),
  prompt: z.string().trim().min(1).max(200_000).optional(),
  rrule: z.string().trim().min(1).max(500).optional(),
  status: z.enum(["ENABLED", "PAUSED"]).optional(),
  agent: AgentKindSchema.optional(),
  approvalPolicy: ApprovalPolicySchema.optional(),
  cwd: z.string().trim().min(1).max(20_000).optional(),
  cwds: z.array(z.string().trim().min(1).max(20_000)).max(20).optional(),
  accountId: z.string().min(1).max(100).nullable().optional(),
  model: z.string().min(1).max(300).nullable().optional(),
  reasoningEffort: z.string().min(1).max(100).nullable().optional(),
  mode: z.enum(["default", "plan"]).nullable().optional(),
  targetThreadId: z.string().min(1).max(500).nullable().optional(),
});

export const C2SScheduleIdSchema = z.object({
  type: z.enum(["schedule.get", "schedule.pause", "schedule.resume", "schedule.delete", "schedule.run"]),
  requestId: z.string().min(1).max(100).optional(),
  operationId: z.string().min(1).max(200).optional(),
  id: z.string().min(1).max(100),
});

export const S2CScheduleResultSchema = z.object({
  type: z.literal("schedule.result"),
  requestId: z.string().min(1).max(100).optional(),
  ok: z.boolean(),
  schedules: z.array(ScheduledAgentTaskSchema).max(500).optional(),
  task: ScheduledAgentTaskSchema.optional(),
  session: SessionInfoSchema.optional(),
  queued: z.boolean().optional(),
  deleted: z.boolean().optional(),
  error: z.string().max(2_000).optional(),
});

export const C2SMessageSchema = z.discriminatedUnion("type", [
  C2SHelloSchema,
  C2SConnectionPingSchema,
  // Only on a paired WS with relay.park.v1. Resume returns a fresh
  // hello.ok on the existing channel, without resetting either counter.
  z.object({ type: z.literal("connection.park") }),
  z.object({ type: z.literal("connection.resume") }),
  C2SSessionCreateSchema,
  C2SSessionForkSchema,
  C2SSessionLifecycleSchema,
  C2SSessionHistorySchema,
  C2SConversationSearchSchema,
  C2SAgentAccountsListSchema,
  C2SAgentAccountCreateSchema,
  C2SAgentAccountApiCreateSchema,
  C2SAgentAccountApiConfigureSchema,
  C2SAgentAccountApiTestSchema,
  C2SAgentAccountApiModelsGetSchema,
  C2SAgentAccountConfigGetSchema,
  C2SAgentAccountConfigSetSchema,
  C2SModelSourceActionSchema,
  C2SBotActionSchema,
  C2SAgentAccountRenameSchema,
  C2SAgentAccountSetDefaultSchema,
  C2SAgentAccountLoginSchema,
  C2SAgentAccountCredentialSetSchema,
  C2SAgentAccountLogoutSchema,
  C2SAgentAccountDeleteSchema,
  C2SSessionAttachSchema,
  C2SSessionDetachSchema,
  C2SChatSendSchema,
  C2SChatQueueRemoveSchema,
  C2SChatQueueGuideSchema,
  C2SChatCompleteSchema,
  C2SLaunchModelsGetSchema,
  C2SAgentModelsGetSchema,
  C2SAgentModelSetSchema,
  C2SAgentModesGetSchema,
  C2SAgentModeSetSchema,
  C2SAgentCompactSchema,
  C2SToolOutputGetSchema,
  C2SChatAttachmentGetSchema,
  C2STermInputSchema,
  C2SPushRegisterSchema,
  C2SPushRespondSchema,
  C2STermSizeSchema,
  C2STermResizeSchema,
  C2STermAckSchema,
  C2SPermissionRespondSchema,
  C2SQuestionRespondSchema,
  C2SSubagentSendSchema,
  C2SSubagentHistoryGetSchema,
  C2SSessionInterruptSchema,
  C2SSessionKillSchema,
  C2SApprovalPolicySetSchema,
  C2SWorkspaceListSchema,
  C2SWorkspaceSummarySchema,
  C2SFsListSchema,
  C2SFsReadSchema,
  C2SFsWriteSchema,
  C2SFsGetSchema,
  C2SFsPutSchema,
  C2SFsMkdirSchema,
  C2SFsRemoveSchema,
  C2SFsRenameSchema,
  C2SGitStatusSchema,
  C2SGitDiffSchema,
  C2SGitStageSchema,
  C2SGitDiscardSchema,
  C2SGitCommitSchema,
  C2SUsageGetSchema,
  C2SOrchestrationSnapshotSchema,
  C2SOrchestrationOperationGetSchema,
  C2SOrchestrationExecutionGetSchema,
  C2SOrchestrationGateResolveSchema,
  C2SOrchestrationRunCreateSchema,
  C2SOrchestrationRunCompleteSchema,
  C2SOrchestrationRunAbandonSchema,
  C2SOrchestrationRunDeleteSchema,
  C2SOrchestrationTaskCreateSchema,
  C2SOrchestrationTaskCancelSchema,
  C2SOrchestrationTaskRetrySchema,
  C2SOrchestrationWorkerStartSchema,
  C2SOrchestrationWorkerStopSchema,
  C2SOrchestrationGraphCreateSchema,
  C2SOrchestrationGraphApplySchema,
  C2SOrchestrationAutomationStartSchema,
  C2SOrchestrationAutomationPauseSchema,
  C2SScheduleListSchema,
  C2SScheduleCreateSchema,
  C2SScheduleUpdateSchema,
  C2SScheduleIdSchema,
  C2SOrchestrationWorktreeInspectSchema,
  C2SOrchestrationWorktreeCleanupSchema,
]);

// ---------------------------------------------------------------- S → C

export const S2CHelloOkSchema = z.object({
  type: z.literal("hello.ok"),
  host: HostInfoSchema,
  sessions: z.array(SessionInfoSchema),
});

/** 对 connection.ping 的加密回显。 */
export const S2CConnectionPongSchema = z.object({
  type: z.literal("connection.pong"),
  id: z.string().min(1).max(128),
  /** On split transports a handoff also waits for this many bulk replies. */
  bulkThrough: z.number().int().nonnegative().optional(),
});

export const S2CSessionStateSchema = z.object({
  type: z.literal("session.state"),
  session: SessionInfoSchema,
});

export const S2CTermSnapshotSchema = z.object({
  type: z.literal("term.snapshot"),
  sid,
  /** @xterm/addon-serialize 输出的 ANSI 串(含颜色/光标/scrollback) */
  ansi: z.string(),
  dataB64: z.string().optional(),
  seq,
  cols,
  rows,
});

export const S2CTermOutputSchema = z.object({
  events: z.array(z.discriminatedUnion("type", [
    z.object({ type: z.literal("output"), dataB64: z.string() }),
    z.object({ type: z.literal("resize"), size: z.object({ cols, rows }) }),
  ])).max(64).optional(),
  type: z.literal("term.output"),
  /** Only after opt-in. dataB64 is empty when ansi carries the page. */
  ansi: z.string().optional(),
  baseSeq: seq.optional(),
  replay: z.boolean().optional(),
  sid,
  dataB64: z.string(),
  seq,
});

// ---------------------------------------------------------------- 结构化轨事件
//
// 各 agent 适配器(opencode SSE / Claude Agent SDK / Codex app-server)统一归一化
// 到下面这组事件。客户端只认这套,不感知后端差异。
// 每条带 evSeq(会话内单调),attach 时用 chat.snapshot 一次性补齐历史。

export const ChatRoleSchema = z.enum(["user", "assistant"]);

export const ToolStateSchema = z.enum(["running", "success", "failed"]);

/** 助手文本增量;textId 用于把同一段文本的多次增量归并 */
export const AgentTextDeltaSchema = z.object({
  kind: z.literal("text.delta"),
  msgId: z.string(),
  textId: z.string(),
  delta: z.string(),
  /** Codex item/completed is authoritative; replace previously streamed text when set. */
  replace: z.boolean().optional(),
  phase: z.enum(["commentary", "final_answer"]).optional(),
  agentId: z.string().min(1).max(500).optional(),
});

/** 推理(thinking)增量,UI 默认折叠 */
export const AgentReasoningDeltaSchema = z.object({
  kind: z.literal("reasoning.delta"),
  msgId: z.string(),
  delta: z.string(),
  agentId: z.string().min(1).max(500).optional(),
});

/**
 * 文件改动的 diff。
 * 手机上审批"改文件"时,只给路径等于让用户盲批 —— 必须能看到改了哪几行。
 */
export const FileDiffSchema = z.object({
  path: z.string(),
  /** unified diff 正文(不含 ---/+++ 文件头),行首为 ' ' / '+' / '-' */
  patch: z.string(),
  additions: z.number().int().nonnegative(),
  deletions: z.number().int().nonnegative(),
  /** patch 因过大被截断 */
  truncated: z.boolean().optional(),
});

// Older Rust daemons serialize an absent tool diff as null. Normalize it to
// undefined so existing renderers keep the same optional-field contract.
const OptionalFileDiffSchema = z.preprocess((value) => value === null ? undefined : value, FileDiffSchema.optional());

export const AgentToolStartSchema = z.object({
  kind: z.literal("tool.start"),
  msgId: z.string(),
  callId: z.string(),
  tool: z.string(),
  /** 参数摘要(适配器裁剪过,避免大 payload 过网) */
  summary: z.string(),
  /** 文件类工具:改动内容 */
  diff: OptionalFileDiffSchema,
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentToolEndSchema = z.object({
  kind: z.literal("tool.end"),
  callId: z.string(),
  state: ToolStateSchema,
  /** 结果摘要或错误信息 */
  summary: z.string(),
  /** 完整输出比摘要长,可用 tool.output.get 按需拉取 */
  hasMore: z.boolean().optional(),
  diff: OptionalFileDiffSchema,
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentPermissionRequestSchema = z.object({
  kind: z.literal("permission.request"),
  reqId: z.string(),
  /** 动作标识,如 "bash" / "edit" */
  action: z.string(),
  /** 涉及的资源(命令行、文件路径…) */
  resources: z.array(z.string()),
  summary: z.string(),
  /** 改文件类审批:待应用的改动,让用户看清再决定 */
  diff: OptionalFileDiffSchema,
  agentId: z.string().min(1).max(500).optional(),
});

/**
 * 被策略自动批准的一次调用。
 * 之所以还要发这条:自动批准是为了不打断,不是为了瞒着用户 ——
 * 聊天里必须留下痕迹,事后能翻出"那 20 分钟它到底动了什么"。
 */
export const AgentPermissionAutoSchema = z.object({
  kind: z.literal("permission.auto"),
  reqId: z.string(),
  action: z.string(),
  summary: z.string(),
  /** 当时生效的策略,便于回溯是哪一档放的行 */
  policy: ApprovalPolicySchema,
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentPermissionResolvedSchema = z.object({
  kind: z.literal("permission.resolved"),
  reqId: z.string(),
  // Older records and interrupted requests have no decision.
  reply: PermissionReplySchema.optional(),
  action: z.string().optional(),
  summary: z.string().optional(),
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentQuestionOptionSchema = z.object({
  label: z.string().min(1).max(300),
  description: z.string().max(2000).optional(),
  /** Claude 可选项可携带 Markdown/HTML 预览；移动端先按文本展示。 */
  preview: z.string().max(20000).optional(),
});

export const AgentQuestionSchema = z.object({
  id: z.string().min(1).max(300),
  header: z.string().max(100),
  question: z.string().min(1).max(10000),
  options: z.array(AgentQuestionOptionSchema).max(10),
  multiSelect: z.boolean(),
  allowOther: z.boolean(),
  secret: z.boolean().optional(),
});

export const AgentQuestionRequestSchema = z.object({
  kind: z.literal("question.request"),
  reqId: z.string().min(1),
  questions: z.array(AgentQuestionSchema).min(1).max(4),
  autoResolutionMs: z.number().int().min(1000).max(24 * 60 * 60 * 1000).optional(),
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentQuestionResolvedSchema = z.object({
  kind: z.literal("question.resolved"),
  reqId: z.string().min(1),
  questions: z.array(AgentQuestionSchema).max(4).optional(),
  answers: z.array(AgentQuestionAnswerSchema).max(4),
  cancelled: z.boolean().optional(),
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentSubagentStartedSchema = z.object({
  kind: z.literal("subagent.started"),
  subagent: SubagentInfoSchema,
});

export const AgentSubagentUpdatedSchema = z.object({
  kind: z.literal("subagent.updated"),
  subagentId: z.string().min(1).max(500),
  status: SubagentStatusSchema,
  canMessage: z.boolean().optional(),
  summary: z.string().max(MAX_SUBAGENT_SUMMARY_CHARS).optional(),
});

export const AgentTurnEndSchema = z.object({
  kind: z.literal("turn.end"),
  msgId: z.string(),
  /** Native turn identity and aggregate file changes, when supplied by the provider. */
  turnId: z.string().optional(),
  diffs: z.array(FileDiffSchema).optional(),
  finish: z.string().optional(),
  costUsd: z.number().optional(),
  inputTokens: z.number().int().nonnegative().optional(),
  outputTokens: z.number().int().nonnegative().optional(),
  agentId: z.string().min(1).max(500).optional(),
});

/** DeepSeek Harness 的可视化执行轨迹。相同 recordId 的后续事件会更新原记录。 */
export const AgentTrajectoryRecordSchema = z.object({
  kind: z.literal("trajectory.record"),
  recordId: z.string().min(1).max(500),
  recordKind: z.enum(["turn", "step", "request", "retry", "compaction"]),
  phase: z.enum(["running", "completed", "failed", "info"]),
  title: z.string().min(1).max(500),
  detail: z.string().max(8_000).optional(),
  turn: z.number().int().nonnegative().optional(),
  step: z.number().int().nonnegative().optional(),
  startedAt: z.number().int().nonnegative().optional(),
  durationMs: z.number().int().nonnegative().optional(),
  inputTokens: z.number().int().nonnegative().optional(),
  outputTokens: z.number().int().nonnegative().optional(),
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentUserMessageSchema = z.object({
  kind: z.literal("user.message"),
  msgId: z.string(),
  text: z.string(),
  attachments: z.array(AgentUserAttachmentSchema).max(6).optional(),
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentErrorSchema = z.object({
  kind: z.literal("agent.error"),
  message: z.string(),
  agentId: z.string().min(1).max(500).optional(),
});

export const AgentEventBodySchema = z.discriminatedUnion("kind", [
  AgentUserMessageSchema,
  AgentTextDeltaSchema,
  AgentReasoningDeltaSchema,
  AgentToolStartSchema,
  AgentToolEndSchema,
  AgentPermissionRequestSchema,
  AgentPermissionAutoSchema,
  AgentPermissionResolvedSchema,
  AgentQuestionRequestSchema,
  AgentQuestionResolvedSchema,
  AgentSubagentStartedSchema,
  AgentSubagentUpdatedSchema,
  AgentTrajectoryRecordSchema,
  AgentTurnEndSchema,
  AgentErrorSchema,
]);

export const S2CAgentEventSchema = z.object({
  type: z.literal("agent.event"),
  sid,
  evSeq: seq,
  body: AgentEventBodySchema,
});

/** attach 结构化会话时的历史快照:重放全部已知事件 */
export const S2CChatSnapshotSchema = z.object({
  type: z.literal("chat.snapshot"),
  sid,
  evSeq: seq,
  events: z.array(AgentEventBodySchema),
});

/** 子 Agent 详情页的按需历史；事件沿用统一聊天模型，不新增 Codex 专属 UI。 */
export const S2CSubagentHistorySchema = z.object({
  type: z.literal("subagent.history.result"),
  sid,
  subagentId: z.string().min(1).max(500),
  requestId: z.string().min(1).max(100),
  events: z.array(AgentEventBodySchema),
});

/** 工具完整输出(应 tool.output.get) */
export const S2CToolOutputSchema = z.object({
  type: z.literal("tool.output"),
  sid,
  callId: z.string(),
  output: z.string(),
  /** 即便完整输出也可能被上限截断 */
  truncated: z.boolean().optional(),
});

export const S2CChatAttachmentChunkSchema = z.object({
  type: z.literal("chat.attachment.chunk"),
  sid,
  msgId: z.string().min(1).max(500),
  attachmentId: z.string().regex(/^[A-Za-z0-9._-]+$/).min(1).max(200),
  mimeType: z.enum(["image/jpeg", "image/png", "image/gif", "image/webp"]),
  dataB64: z.string(),
  total: z.number().int().nonnegative(),
  eof: z.boolean(),
  requestId: z.string().min(1).max(100),
});

export const S2CChatSuggestionsSchema = z.object({
  type: z.literal("chat.suggestions"),
  sid,
  requestId: z.string().min(1).max(100),
  kind: ChatSuggestionKindSchema,
  items: z.array(ChatSuggestionSchema).max(50),
});

export const S2CAgentModelsSchema = z.object({
  type: z.literal("agent.models"),
  sid,
  requestId: z.string().min(1).max(100),
  models: z.array(AgentModelSchema).max(100),
  currentModel: z.string().min(1).max(300).nullish().transform(value => value ?? undefined),
  currentEffort: z.string().min(1).max(100).nullish().transform(value => value ?? undefined),
});

/** 创建器的模型目录应答；失败也按 requestId 原路返回，不让界面等到超时。 */
export const S2CLaunchModelsSchema = z.object({
  type: z.literal("launch.models"),
  requestId: z.string().min(1).max(100),
  agent: z.enum(["claude", "codex", "deepseek", "opencode", "pi", "agy"]),
  models: z.array(AgentModelSchema).max(100),
  presets: z.array(AgentPresetSchema).max(100).optional(),
  currentPreset: z.string().min(1).max(300).nullish().transform(value => value ?? undefined),
  currentModel: z.string().min(1).max(300).nullish().transform(value => value ?? undefined),
  currentEffort: z.string().min(1).max(100).nullish().transform(value => value ?? undefined),
  error: z.string().max(2000).optional(),
});

export const S2CAgentModesSchema = z.object({
  type: z.literal("agent.modes"),
  sid,
  requestId: z.string().min(1).max(100),
  modes: z.array(AgentModeSchema).max(20),
  currentMode: z.string().min(1).max(100).nullish().transform(value => value ?? undefined),
});

export const S2CAgentControlResultSchema = z.object({
  type: z.literal("agent.control.result"),
  sid,
  requestId: z.string().min(1).max(100),
  action: z.enum(["model.set", "mode.set", "compact"]),
  ok: z.boolean(),
  message: z.string().max(2000).optional(),
  currentModel: z.string().min(1).max(300).nullish().transform(value => value ?? undefined),
  currentEffort: z.string().min(1).max(100).nullish().transform(value => value ?? undefined),
  currentMode: z.string().min(1).max(100).nullish().transform(value => value ?? undefined),
});

export const S2CPermissionRequestSchema = z.object({
  type: z.literal("permission.request"),
  sid,
  reqId: z.string().min(1),
  tool: z.string(),
  summary: z.string(),
});

export const S2CErrorSchema = z.object({
  type: z.literal("error"),
  revoked: z.boolean().optional(),
  requestId: z.string().optional(),
  requestType: z.string().optional(),
  path: z.string().optional(),
  code: z.enum([
    "auth_failed",
    "not_paired",
    "shell_not_allowed",
    "session_not_found",
    "agent_unavailable",
    "bad_message",
    /** operationId 被复用、revision 过期或任务图有并发冲突。 */
    "conflict",
    /** 已完成认证，但此设备没有执行该控制动作的能力。 */
    "forbidden",
    /** 文件操作:路径越界或权限不足 */
    "denied",
    /** 文件操作:其余失败(不存在、不是文件、过大、IO) */
    "fs_error",
  ]),
  message: z.string(),
  sid: sid.optional(),
  /** 可操作错误的稳定原因；客户端不需要解析人类可读文案。 */
  reason: z.literal("conversation_active_writer").optional(),
});

export const S2CSessionCreateResultSchema = z.object({
  type: z.literal("session.create.result"),
  requestId: z.string().min(1).max(100),
  ok: z.boolean(),
  session: SessionInfoSchema.optional(),
  error: z.string().max(2000).optional(),
  code: S2CErrorSchema.shape.code.optional(),
  reason: S2CErrorSchema.shape.reason,
});

// ---------------------------------------------------------------- 文件操作应答

export const FsEntrySchema = z.object({
  name: z.string(),
  /** 目录 / 普通文件 / 符号链接(链接不跟随,避免绕过根约束) */
  kind: z.enum(["dir", "file", "symlink", "other"]),
  size: z.number().int().nonnegative(),
  mtime: z.number().int().nonnegative(),
});

export const S2CFsListingSchema = z.object({
  type: z.literal("fs.listing"),
  sid,
  path: z.string(),
  entries: z.array(FsEntrySchema),
});

/** Read-only metadata for a session's workspace, correlated separately from Git operations. */
export const S2CWorkspaceSummarySchema = z.object({
  type: z.literal("workspace.summary.result"),
  sid,
  requestId: z.string().min(1).max(100),
  branch: z.string().max(2000).nullable(),
  /** Total regular-file bytes, excluding symlinks; incomplete scans are lower bounds. */
  sizeBytes: z.number().int().nonnegative().nullable(),
  sizeComplete: z.boolean(),
  checkedAt: z.number().int().nonnegative(),
});

/** 新建会话目录选择器的浏览结果;失败也原路返回,避免无 sid 请求只能超时。 */
export const S2CWorkspaceListingSchema = z.object({
  type: z.literal("workspace.listing"),
  /** 旧 daemon 不返回；新版用于维持“此电脑 / 盘符”的导航状态。 */
  root: z.union([
    z.literal("home"),
    z.literal("computer"),
    z.string().regex(/^[A-Za-z]:$/),
  ]).optional(),
  /** 相对于用户 home 的路径 */
  path: relPath,
  /** 选中后可直接交给 session.create 的绝对路径 */
  cwd: z.string(),
  entries: z.array(FsEntrySchema),
  error: z.string().optional(),
});

/** 本机原生会话搜索有独立 requestId，不与尚未创建的 Prospero sid 混用。 */
export const S2CConversationResultsSchema = z.object({
  type: z.literal("conversation.results"),
  requestId: z.string().min(1).max(100),
  agent: z.enum(["claude", "codex", "deepseek", "pi", "agy"]),
  conversations: z.array(ResumableConversationSchema).max(50),
  error: z.string().max(2000).optional(),
});

export const S2CAgentAccountsResultSchema = z.object({
  type: z.literal("agent.accounts.result"),
  requestId: z.string().min(1).max(100),
  action: z.enum([
    "list",
    "create",
    "api_create",
    "api_configure",
    "api_test",
    "rename",
    "default",
    "login",
    "credential",
    "logout",
    "delete",
  ]),
  ok: z.boolean(),
  accounts: z.array(AgentAccountSchema).max(100),
  missingAgents: z.array(AgentKindSchema).optional(),
  accountId: z.string().min(1).max(100).optional(),
  validation: AgentApiValidationSchema.optional(),
  engineValidation: AgentApiEngineValidationSchema.optional(),
  /** login 会新建官方 CLI 的交互终端，客户端可直接打开。 */
  sessionId: sid.optional(),
  error: z.string().max(2000).optional(),
});

export const S2CFsContentSchema = z.object({
  type: z.literal("fs.content"),
  sid,
  path: z.string(),
  contentB64: z.string(),
  size: z.number().int().nonnegative(),
  /** 超过可编辑上限被截断:此时不允许保存,否则会截断原文件 */
  truncated: z.boolean(),
  /** 含 NUL 字节等,不能当文本编辑 */
  binary: z.boolean(),
});

export const S2CFsWrittenSchema = z.object({
  type: z.literal("fs.written"),
  sid,
  path: z.string(),
  size: z.number().int().nonnegative(),
});

export const S2CFsChunkSchema = z.object({
  type: z.literal("fs.chunk"),
  sid,
  path: z.string(),
  offset: z.number().int().nonnegative(),
  dataB64: z.string(),
  /** 整个文件的大小,客户端据此算进度 */
  total: z.number().int().nonnegative(),
  eof: z.boolean(),
});

/** 变更类操作的通用应答;客户端据此刷新列表 */
export const S2CFsDoneSchema = z.object({
  type: z.literal("fs.done"),
  sid,
  path: z.string(),
  op: z.enum(["mkdir", "remove", "rename"]),
});

export const GitFileSchema = z.object({
  path: z.string(),
  /** porcelain 的 X 位(暂存区) */
  index: z.string(),
  /** porcelain 的 Y 位(工作区) */
  worktree: z.string(),
  untracked: z.boolean(),
});

export const S2CGitStatusSchema = z.object({
  type: z.literal("git.status.result"),
  sid,
  /** 不是 git 仓库时为 null */
  branch: z.string().nullable(),
  ahead: z.number().int().nonnegative(),
  behind: z.number().int().nonnegative(),
  files: z.array(GitFileSchema),
  staged: z.boolean(),
});

export const S2CGitDiffSchema = z.object({
  type: z.literal("git.diff.result"),
  sid,
  path: z.string(),
  patch: z.string(),
});

export const S2CGitDoneSchema = z.object({
  type: z.literal("git.done"),
  sid,
  op: z.enum(["stage", "unstage", "discard", "commit"]),
  /** commit 时带短 hash */
  detail: z.string().optional(),
});

/** 一个限流窗口的使用情况 */
export const UsageWindowSchema = z.object({
  /** 给人看的窗口名,如「5 小时」「7 天」 */
  label: z.string(),
  /** 已用百分比 0–100 */
  utilization: z.number().min(0).max(100),
  /** 窗口重置时间(ISO);拿不到则省略 */
  resetsAt: z.string().optional(),
});

export const UsageDailyBucketSchema = z.object({
  date: z.string().min(1).max(40),
  tokens: z.number().int().nonnegative(),
});

const CodexAccountUsageFields = {
  lifetimeTokens: z.number().int().nonnegative().optional(),
  creditsUnlimited: z.boolean().optional(),
  creditsBalance: z.string().max(120).optional(),
  spendLimit: z.string().max(120).optional(),
  spendUsed: z.string().max(120).optional(),
  spendRemainingPercent: z.number().min(0).max(100).optional(),
  dailyUsage: z.array(UsageDailyBucketSchema).max(31).optional(),
};

/**
 * 一个 agent 账号的用量。
 *
 * 限流是按【账号】走的,而账号是按 agent 分的 —— claude 的 5 小时窗口和 codex
 * 的 7 天窗口互不相干,各自有各自的套餐。主机页要同时回答"我这几个订阅还剩多少",
 * 所以得是一组,而不是随便挑一个会话去问。
 */
export const UsageAccountSchema = z.object({
  agent: AgentKindSchema,
  accountId: z.string().min(1).max(100).optional(),
  accountName: z.string().min(1).max(80).optional(),
  source: z.enum(["subscription", "api", "unknown"]).optional(),
  available: z.boolean(),
  subscription: z.string().nullable().optional(),
  costUsd: z.number().nonnegative().optional(),
  inputTokens: z.number().int().nonnegative().optional(),
  outputTokens: z.number().int().nonnegative().optional(),
  ...CodexAccountUsageFields,
  windows: z.array(UsageWindowSchema),
  reason: z.string().optional(),
});

/**
 * 用量与限流。
 *
 * 【available 只回答"有没有东西可看"】曾经把它和"有没有套餐限流窗口"混为一谈,
 * 结果 codex 明明报了 token 和花费,却因为没有窗口而整个显示成"不可用"。
 * 用量和限流是两件事:几乎所有 agent 都有前者,只有 claude.ai 订阅会话有后者。
 */
export const S2CUsageSchema = z.object({
  type: z.literal("usage.result"),
  sid: sid.optional(),
  available: z.boolean(),
  /** 套餐类型(pro / max / team / enterprise),API key 会话为 null */
  subscription: z.string().nullable().optional(),
  /** 本会话累计花费 */
  costUsd: z.number().nonnegative().optional(),
  inputTokens: z.number().int().nonnegative().optional(),
  outputTokens: z.number().int().nonnegative().optional(),
  ...CodexAccountUsageFields,
  /** 套餐限流窗口;只有 claude.ai 订阅会话才有 */
  windows: z.array(UsageWindowSchema).optional(),
  /** 没有窗口时说明原因(不代表没有用量数据) */
  reason: z.string().optional(),
  /**
   * 按 agent 分开的账号用量;只有账号级查询(usage.get 不带 sid)才有。
   * 顶层那几个字段仍是"其中一个"的值,为的是老客户端不至于什么都看不到。
   */
  accounts: z.array(UsageAccountSchema).optional(),
});

export const S2COrchestrationSnapshotSchema = z.object({
  type: z.literal("orchestration.snapshot"),
  snapshot: OrchestrationSnapshotSchema,
});

export const S2CMessageSchema = z.discriminatedUnion("type", [
  S2CSessionCreateResultSchema,
  S2CSessionForkResultSchema,
  S2CSessionLifecycleResultSchema,
  S2CSessionHistorySchema,
  S2CHelloOkSchema,
  S2CConnectionPongSchema,
  z.object({ type: z.literal("connection.parked") }),
  S2CSessionStateSchema,
  S2CTermSnapshotSchema,
  S2CPushResultSchema,
  S2CTermSizeStateSchema,
  S2CTermOutputSchema,
  S2CAgentEventSchema,
  S2CChatSnapshotSchema,
  S2CSubagentHistorySchema,
  S2CChatSuggestionsSchema,
  S2CLaunchModelsSchema,
  S2CAgentModelsSchema,
  S2CAgentModesSchema,
  S2CAgentControlResultSchema,
  S2CToolOutputSchema,
  S2CChatAttachmentChunkSchema,
  S2CPermissionRequestSchema,
  S2CErrorSchema,
  S2CWorkspaceListingSchema,
  S2CWorkspaceSummarySchema,
  S2CConversationResultsSchema,
  S2CAgentAccountsResultSchema,
  S2CAgentAccountApiModelsResultSchema,
  S2CAgentAccountConfigResultSchema,
  S2CModelSourceResultSchema,
  S2CBotResultSchema,
  S2CBotsChangedSchema,
  S2CScheduleResultSchema,
  S2CFsListingSchema,
  S2CFsContentSchema,
  S2CFsWrittenSchema,
  S2CFsChunkSchema,
  S2CFsDoneSchema,
  S2CGitStatusSchema,
  S2CGitDiffSchema,
  S2CGitDoneSchema,
  S2CUsageSchema,
  S2COrchestrationSnapshotSchema,
  S2COrchestrationOperationResultSchema,
  S2COrchestrationExecutionResultSchema,
]);

// ---------------------------------------------------------------- 配对 QR 载荷

export const PairingPayloadSchema = z.object({
  v: z.number().int().nonnegative(),
  name: z.string().min(1),
  /** 全部网卡候选地址(en0 / utun* …),客户端并发竞速；relay-only 时可为空。 */
  addrs: z.array(z.string().min(1)).max(64),
  port: z.number().int().min(1).max(65535),
  token: z.string().min(16),
  /** daemon X25519 公钥(base64) */
  pubKey: b64Key32,
  /** 可选的公网 relay 路由；其中 token 不是上面的 E2E pairing token。 */
  relay: RelayPairingSchema.optional(),
}).superRefine((payload, ctx) => {
  if (payload.addrs.length === 0 && payload.relay === undefined) {
    ctx.addIssue({
      code: z.ZodIssueCode.custom,
      path: ["addrs"],
      message: "at least one direct address or relay is required",
    });
  }
});

// ---------------------------------------------------------------- 推断类型与解析入口

export type AgentKind = z.infer<typeof AgentKindSchema>;
export type CodeAgentKind = z.infer<typeof CodeAgentKindSchema>;
export type AgentCredentialKind = z.infer<typeof AgentCredentialKindSchema>;
export type AgentApiProvider = z.infer<typeof AgentApiProviderSchema>;
export type AgentApiProtocol = z.infer<typeof AgentApiProtocolSchema>;
export type AgentReasoningEffort = z.infer<typeof AgentReasoningEffortSchema>;
export type AgentApiCatalogModel = z.infer<typeof AgentApiCatalogModelSchema>;
export type AgentAccountFeatureError = z.infer<typeof AgentAccountFeatureErrorSchema>;
export type AgentAccountConfig = z.infer<typeof AgentAccountConfigSchema>;
export type C2SAgentAccountApiModelsGet = z.infer<typeof C2SAgentAccountApiModelsGetSchema>;
export type C2SAgentAccountConfigGet = z.infer<typeof C2SAgentAccountConfigGetSchema>;
export type C2SAgentAccountConfigSet = z.infer<typeof C2SAgentAccountConfigSetSchema>;
export type S2CAgentAccountApiModelsResult = z.infer<typeof S2CAgentAccountApiModelsResultSchema>;
export type S2CAgentAccountConfigResult = z.infer<typeof S2CAgentAccountConfigResultSchema>;
export type AgentApiProfile = z.infer<typeof AgentApiProfileSchema>;
export type AgentExecutionEngine = z.infer<typeof AgentExecutionEngineSchema>;
export type AgentAccountCapabilities = z.infer<typeof AgentAccountCapabilitiesSchema>;
export type AgentModelCapabilities = z.infer<typeof AgentModelCapabilitiesSchema>;
export type AgentApiValidation = z.infer<typeof AgentApiValidationSchema>;
export type AgentApiEngineValidation = z.infer<typeof AgentApiEngineValidationSchema>;
export type AgentModelCapabilitySupport = z.infer<typeof AgentModelCapabilitySupportSchema>;
export type AgentAccountStatus = z.infer<typeof AgentAccountStatusSchema>;
export type AgentAccount = z.infer<typeof AgentAccountSchema>;
export type SessionKind = z.infer<typeof SessionKindSchema>;
export type SessionStatus = z.infer<typeof SessionStatusSchema>;
export type SessionInfo = z.infer<typeof SessionInfoSchema>;
export type HostInfo = z.infer<typeof HostInfoSchema>;
export type PermissionReply = z.infer<typeof PermissionReplySchema>;
export type ApprovalPolicy = z.infer<typeof ApprovalPolicySchema>;
export type ChatDelivery = z.infer<typeof ChatDeliverySchema>;
export type ChatSuggestionKind = z.infer<typeof ChatSuggestionKindSchema>;
export type ChatSuggestion = z.infer<typeof ChatSuggestionSchema>;
export type QueuedChatMessage = z.infer<typeof QueuedChatMessageSchema>;
export type AgentModel = z.infer<typeof AgentModelSchema>;
export type AgentMode = z.infer<typeof AgentModeSchema>;
export type AgentControls = z.infer<typeof AgentControlsSchema>;
export type SubagentStatus = z.infer<typeof SubagentStatusSchema>;
export type SubagentInfo = z.infer<typeof SubagentInfoSchema>;
export type C2SHello = z.infer<typeof C2SHelloSchema>;
export type C2SConnectionPing = z.infer<typeof C2SConnectionPingSchema>;
export type C2SSessionCreate = z.infer<typeof C2SSessionCreateSchema>;
export type C2SOrchestrationSnapshot = z.infer<typeof C2SOrchestrationSnapshotSchema>;
export type C2SOrchestrationGateResolve = z.infer<typeof C2SOrchestrationGateResolveSchema>;
export type C2SOrchestrationRunCreate = z.infer<typeof C2SOrchestrationRunCreateSchema>;
export type C2SOrchestrationRunComplete = z.infer<typeof C2SOrchestrationRunCompleteSchema>;
export type C2SOrchestrationRunAbandon = z.infer<typeof C2SOrchestrationRunAbandonSchema>;
export type C2SOrchestrationRunDelete = z.infer<typeof C2SOrchestrationRunDeleteSchema>;
export type C2SOrchestrationTaskCreate = z.infer<typeof C2SOrchestrationTaskCreateSchema>;
export type C2SOrchestrationTaskCancel = z.infer<typeof C2SOrchestrationTaskCancelSchema>;
export type C2SOrchestrationTaskRetry = z.infer<typeof C2SOrchestrationTaskRetrySchema>;
export type C2SOrchestrationWorkerStart = z.infer<typeof C2SOrchestrationWorkerStartSchema>;
export type C2SOrchestrationWorkerStop = z.infer<typeof C2SOrchestrationWorkerStopSchema>;
export type OrchestrationGraphNodeInput = z.infer<typeof OrchestrationGraphNodeInputSchema>;
export type C2SOrchestrationGraphCreate = z.infer<typeof C2SOrchestrationGraphCreateSchema>;
export type C2SOrchestrationGraphApply = z.infer<typeof C2SOrchestrationGraphApplySchema>;
export type C2SOrchestrationAutomationStart = z.infer<typeof C2SOrchestrationAutomationStartSchema>;
export type C2SOrchestrationAutomationPause = z.infer<typeof C2SOrchestrationAutomationPauseSchema>;
export type ScheduledAgentTask = z.infer<typeof ScheduledAgentTaskSchema>;
export type C2SScheduleList = z.infer<typeof C2SScheduleListSchema>;
export type C2SScheduleCreate = z.infer<typeof C2SScheduleCreateSchema>;
export type C2SScheduleUpdate = z.infer<typeof C2SScheduleUpdateSchema>;
export type C2SScheduleId = z.infer<typeof C2SScheduleIdSchema>;
export type S2CScheduleResult = z.infer<typeof S2CScheduleResultSchema>;
export type C2SOrchestrationWorktreeInspect = z.infer<typeof C2SOrchestrationWorktreeInspectSchema>;
export type C2SOrchestrationWorktreeCleanup = z.infer<typeof C2SOrchestrationWorktreeCleanupSchema>;
export type ResumableConversation = z.infer<typeof ResumableConversationSchema>;
export type C2SConversationSearch = z.infer<typeof C2SConversationSearchSchema>;
export type C2SAgentAccountsList = z.infer<typeof C2SAgentAccountsListSchema>;
export type C2SAgentAccountCreate = z.infer<typeof C2SAgentAccountCreateSchema>;
export type C2SAgentAccountApiCreate = z.infer<typeof C2SAgentAccountApiCreateSchema>;
export type C2SAgentAccountApiConfigure = z.infer<typeof C2SAgentAccountApiConfigureSchema>;
export type C2SAgentAccountApiTest = z.infer<typeof C2SAgentAccountApiTestSchema>;
export type C2SAgentAccountRename = z.infer<typeof C2SAgentAccountRenameSchema>;
export type C2SAgentAccountSetDefault = z.infer<typeof C2SAgentAccountSetDefaultSchema>;
export type C2SAgentAccountLogin = z.infer<typeof C2SAgentAccountLoginSchema>;
export type C2SAgentAccountCredentialSet = z.infer<typeof C2SAgentAccountCredentialSetSchema>;
export type C2SAgentAccountLogout = z.infer<typeof C2SAgentAccountLogoutSchema>;
export type C2SAgentAccountDelete = z.infer<typeof C2SAgentAccountDeleteSchema>;
export type C2SWorkspaceList = z.infer<typeof C2SWorkspaceListSchema>;
export type C2SSessionAttach = z.infer<typeof C2SSessionAttachSchema>;
export type C2SChatSend = z.infer<typeof C2SChatSendSchema>;
export type C2SChatQueueRemove = z.infer<typeof C2SChatQueueRemoveSchema>;
export type C2SChatQueueGuide = z.infer<typeof C2SChatQueueGuideSchema>;
export type C2SChatComplete = z.infer<typeof C2SChatCompleteSchema>;
export type C2SLaunchModelsGet = z.infer<typeof C2SLaunchModelsGetSchema>;
export type C2SAgentModelsGet = z.infer<typeof C2SAgentModelsGetSchema>;
export type C2SAgentModelSet = z.infer<typeof C2SAgentModelSetSchema>;
export type C2SAgentModesGet = z.infer<typeof C2SAgentModesGetSchema>;
export type C2SAgentModeSet = z.infer<typeof C2SAgentModeSetSchema>;
export type C2SAgentCompact = z.infer<typeof C2SAgentCompactSchema>;
export type C2SToolOutputGet = z.infer<typeof C2SToolOutputGetSchema>;
export type C2SChatAttachmentGet = z.infer<typeof C2SChatAttachmentGetSchema>;
export type FileDiff = z.infer<typeof FileDiffSchema>;
export type S2CToolOutput = z.infer<typeof S2CToolOutputSchema>;
export type S2CChatAttachmentChunk = z.infer<typeof S2CChatAttachmentChunkSchema>;
export type C2STermInput = z.infer<typeof C2STermInputSchema>;
export type C2STermSize = z.infer<typeof C2STermSizeSchema>;
export type C2STermResize = z.infer<typeof C2STermResizeSchema>;
export type C2STermAck = z.infer<typeof C2STermAckSchema>;
export type C2SPermissionRespond = z.infer<typeof C2SPermissionRespondSchema>;
export type AgentQuestionAnswer = z.infer<typeof AgentQuestionAnswerSchema>;
export type C2SQuestionRespond = z.infer<typeof C2SQuestionRespondSchema>;
export type C2SSubagentSend = z.infer<typeof C2SSubagentSendSchema>;
export type C2SSubagentHistoryGet = z.infer<typeof C2SSubagentHistoryGetSchema>;
export type C2SMessage = z.infer<typeof C2SMessageSchema>;
export type Attachment = z.infer<typeof AttachmentSchema>;
export type AgentUserAttachment = z.infer<typeof AgentUserAttachmentSchema>;
export type UsageWindow = z.infer<typeof UsageWindowSchema>;
export type UsageAccount = z.infer<typeof UsageAccountSchema>;
export type OrchestrationAutomation = z.infer<typeof OrchestrationAutomationSchema>;
export type OrchestrationRun = z.infer<typeof OrchestrationRunSchema>;
export type OrchestrationTask = z.infer<typeof OrchestrationTaskSchema>;
export type OrchestrationDispatch = z.infer<typeof OrchestrationDispatchSchema>;
export type OrchestrationWorktreeInspection = z.infer<typeof OrchestrationWorktreeInspectionSchema>;
export type OrchestrationWorktreeAsset = z.infer<typeof OrchestrationWorktreeAssetSchema>;
export type OrchestrationGate = z.infer<typeof OrchestrationGateSchema>;
export type OrchestrationSnapshot = z.infer<typeof OrchestrationSnapshotSchema>;
export type FsEntry = z.infer<typeof FsEntrySchema>;
export type WorkspaceListing = z.infer<typeof S2CWorkspaceListingSchema>;
export type ConversationResults = z.infer<typeof S2CConversationResultsSchema>;
export type LaunchModels = z.infer<typeof S2CLaunchModelsSchema>;
export type AgentPreset = z.infer<typeof AgentPresetSchema>;
export type AgentAccountsResult = z.infer<typeof S2CAgentAccountsResultSchema>;
export type GitFile = z.infer<typeof GitFileSchema>;
export type ChatRole = z.infer<typeof ChatRoleSchema>;
export type ToolState = z.infer<typeof ToolStateSchema>;
export type AgentEventBody = z.infer<typeof AgentEventBodySchema>;
export type AgentTextDelta = z.infer<typeof AgentTextDeltaSchema>;
export type AgentToolStart = z.infer<typeof AgentToolStartSchema>;
export type AgentToolEnd = z.infer<typeof AgentToolEndSchema>;
export type AgentPermissionRequest = z.infer<typeof AgentPermissionRequestSchema>;
export type AgentQuestion = z.infer<typeof AgentQuestionSchema>;
export type AgentQuestionRequest = z.infer<typeof AgentQuestionRequestSchema>;
export type AgentQuestionResolved = z.infer<typeof AgentQuestionResolvedSchema>;
export type AgentSubagentStarted = z.infer<typeof AgentSubagentStartedSchema>;
export type AgentSubagentUpdated = z.infer<typeof AgentSubagentUpdatedSchema>;
export type AgentTrajectoryRecord = z.infer<typeof AgentTrajectoryRecordSchema>;
export type AgentTurnEnd = z.infer<typeof AgentTurnEndSchema>;
export type S2CHelloOk = z.infer<typeof S2CHelloOkSchema>;
export type S2CConnectionPong = z.infer<typeof S2CConnectionPongSchema>;
export type S2CSessionState = z.infer<typeof S2CSessionStateSchema>;
export type S2CSessionCreateResult = z.infer<typeof S2CSessionCreateResultSchema>;
export type S2CTermSnapshot = z.infer<typeof S2CTermSnapshotSchema>;
export type S2CTermSizeState = z.infer<typeof S2CTermSizeStateSchema>;
export type S2CTermOutput = z.infer<typeof S2CTermOutputSchema>;
export type S2CAgentEvent = z.infer<typeof S2CAgentEventSchema>;
export type S2CChatSnapshot = z.infer<typeof S2CChatSnapshotSchema>;
export type S2CSubagentHistory = z.infer<typeof S2CSubagentHistorySchema>;
export type S2CChatSuggestions = z.infer<typeof S2CChatSuggestionsSchema>;
export type S2CLaunchModels = z.infer<typeof S2CLaunchModelsSchema>;
export type S2CAgentModels = z.infer<typeof S2CAgentModelsSchema>;
export type S2CAgentModes = z.infer<typeof S2CAgentModesSchema>;
export type S2CAgentControlResult = z.infer<typeof S2CAgentControlResultSchema>;
export type S2CPermissionRequest = z.infer<typeof S2CPermissionRequestSchema>;
export type S2CError = z.infer<typeof S2CErrorSchema>;
export type S2COrchestrationSnapshot = z.infer<typeof S2COrchestrationSnapshotSchema>;
export type C2SBotAction = z.infer<typeof C2SBotActionSchema>;
export type S2CBotResult = z.infer<typeof S2CBotResultSchema>;
export type S2CBotsChanged = z.infer<typeof S2CBotsChangedSchema>;
export type S2CMessage = z.infer<typeof S2CMessageSchema>;
export type PairingPayload = z.infer<typeof PairingPayloadSchema>;

function summarizeZodError(e: z.ZodError): string {
  return e.issues
    .slice(0, 3)
    .map((i) => `${i.path.join(".") || "(root)"}: ${i.message}`)
    .join("; ");
}

export function parseC2S(v: unknown): C2SMessage {
  const r = C2SMessageSchema.safeParse(v);
  if (!r.success) {
    throw new ProtocolError(`bad C2S message: ${summarizeZodError(r.error)}`, "format");
  }
  // "文本或附件至少有一样"这条跨字段约束不能写成 .refine —— 那会把成员变成
  // ZodEffects,而 discriminatedUnion 只接受纯对象(整个联合会塌成 never)。
  // 所以放在这里,仍然只有协议层一处实现。
  if (
    r.data.type === "chat.send" &&
    r.data.text.trim().length === 0 &&
    (r.data.attachments?.length ?? 0) === 0
  ) {
    throw new ProtocolError("chat.send needs text or at least one attachment", "format");
  }
  if (r.data.type === "session.create" && r.data.goal !== undefined) {
    if (r.data.kind !== "structured") {
      throw new ProtocolError("goal sessions must use the structured track", "format");
    }
    if (r.data.resume !== undefined) {
      throw new ProtocolError("goal sessions cannot resume an existing conversation", "format");
    }
  }
  if (r.data.type === "session.create") {
    if (r.data.resume?.fork === true && r.data.agent !== "codex" && r.data.agent !== "pi") {
      throw new ProtocolError("session.create resume.fork only supports Codex and Pi", "format");
    }
    if (r.data.effort !== undefined && r.data.model === undefined) {
      throw new ProtocolError("session.create effort requires model", "format");
    }
    if (r.data.model !== undefined) {
      if (r.data.kind === "pty") {
        throw new ProtocolError("session.create model requires the structured track", "format");
      }
      if (r.data.agent !== "claude" && r.data.agent !== "codex" && r.data.agent !== "deepseek" && r.data.agent !== "pi" && r.data.agent !== "agy") {
        throw new ProtocolError("session.create model is unavailable for this agent", "format");
      }
    }
    if (r.data.agentPreset !== undefined && r.data.agent !== "deepseek") {
      throw new ProtocolError("session.create agentPreset only supports DeepSeek Harness", "format");
    }
  }
  return r.data;
}

export function parseS2C(v: unknown): S2CMessage {
  const r = S2CMessageSchema.safeParse(v);
  if (!r.success) {
    throw new ProtocolError(`bad S2C message: ${summarizeZodError(r.error)}`, "format");
  }
  return r.data;
}

/**
 * 出站前把会话摘要收进协议上限内。客户端拿整帧做 schema 校验,一个越界的数组
 * 就让 hello.ok 全帧作废、连上即被自己的解析器踢掉;而 SessionInfo 可能来自
 * 旧 supervisor 运行时或落盘快照,只在构造处截断挡不住 —— 这里是最后一道。
 */
export function clampSessionInfo(info: SessionInfo): SessionInfo {
  const subagents = info.subagents;
  if (!subagents || subagents.length <= MAX_SUBAGENTS_PER_SESSION) return info;
  return { ...info, subagents: subagents.slice(-MAX_SUBAGENTS_PER_SESSION) };
}
