import {
  BOT_AVATAR_PRESETS,
  BOT_MEMORY_CATEGORIES,
  BOT_ONESHOT_DELAYS,
  BOT_ROLE_PRESETS,
  BOT_SCHEDULE_PRESETS,
  botMemoryCategoryLabel,
  computeBotOneShotTimestamp,
  formatBotNextRunRelative,
  formatBotScheduleSummary,
  parseFeishuPromptHeader,
  splitBotMemoryItems,
  type AgentKind,
  type BotMemoryCategory,
  type BotMemoryItem,
  type BotOneShotDelayId,
  type BotProactiveNotice,
  type BotTask,
  type BotThread,
  type BotUpsertInput,
  type CodeAgentKind,
  type ModelSource,
  type ModelSourceRoute,
  type PublicBot,
  type SessionStatus,
} from "@prospero/protocol";
import { isReminderInstruction } from "./assistant-conversation";
import { agentForSourceRoute } from "./session-model-sources";

const CODE_AGENTS: readonly CodeAgentKind[] = ["claude", "codex", "opencode", "pi", "agy"];

export function mobileBotWorkingStatus(
  status: SessionStatus | undefined,
): SessionStatus | undefined {
  if (
    status === "running" ||
    status === "starting" ||
    status === "waiting_approval" ||
    status === "waiting_input"
  ) {
    return status;
  }
  return undefined;
}

export const MOBILE_BOT_AGENTS: readonly { id: AgentKind; label: string }[] = [
  { id: "codex", label: "Codex" },
  { id: "claude", label: "Claude Code" },
  { id: "agy", label: "Antigravity (AGY)" },
  { id: "deepseek", label: "DeepSeek Harness" },
  { id: "pi", label: "Pi" },
  { id: "opencode", label: "OpenCode" },
];

export const MOBILE_AVATAR_PRESETS = BOT_AVATAR_PRESETS;
export const MOBILE_ROLE_PRESETS = BOT_ROLE_PRESETS;

export type MobileOneShotDelayId = BotOneShotDelayId;
export const MOBILE_ONESHOT_DELAYS = BOT_ONESHOT_DELAYS;

export function computeOneShotTimestamp(
  preset: MobileOneShotDelayId,
  now = Date.now(),
): number {
  return computeBotOneShotTimestamp(preset, now);
}

export function resolveOneShotTaskRunAt(
  existingTask: Pick<BotTask, "kind" | "runAt"> | null | undefined,
  preset: MobileOneShotDelayId,
  presetTouched: boolean,
  now = Date.now(),
): number {
  if (!presetTouched && existingTask?.kind === "one_shot" && existingTask.runAt) {
    return existingTask.runAt;
  }
  return computeOneShotTimestamp(preset, now);
}

export const MOBILE_SCHEDULE_PRESETS = BOT_SCHEDULE_PRESETS;
export const MOBILE_MEMORY_CATEGORIES = BOT_MEMORY_CATEGORIES.map((c) => ({
  value: c.value,
  label: c.zh,
}));

export function mobileMemoryCategoryLabel(category: BotMemoryCategory): string {
  return botMemoryCategoryLabel(category);
}

export function formatMobileBotSchedule(
  task: Pick<BotTask, "kind" | "rrule" | "runAt">,
): string {
  return formatBotScheduleSummary(task);
}

export function formatMobileNextRunRelative(
  ts: number | null | undefined,
  now = Date.now(),
): string {
  return formatBotNextRunRelative(ts, undefined, now);
}

export function sortMobileBotThreads(threads: readonly BotThread[]): BotThread[] {
  return [...threads].sort((a, b) => {
    if (a.isPrimary !== b.isPrimary) return a.isPrimary ? -1 : 1;
    return b.updatedAt - a.updatedAt;
  });
}

export function formatMobileThreadPreview(thread: BotThread): string {
  const raw = thread.lastMessagePreview?.trim();
  if (!raw) return `${thread.messageCount} 条消息`;
  if (isReminderInstruction(raw, thread.title)) return "查看提醒";
  const parsed = parseFeishuPromptHeader(raw);
  if (parsed.body) return parsed.body;
  return `${thread.messageCount} 条消息`;
}

export function mobileThreadChannelLabel(thread: BotThread): string {
  if (thread.isPrimary) return "主对话";
  if (thread.channel === "feishu_group") return "飞书群";
  if (thread.channel === "feishu_p2p") return "飞书私聊";
  return "话题";
}

export function splitMobileMemoryItems(items: readonly BotMemoryItem[]): {
  active: BotMemoryItem[];
  archived: BotMemoryItem[];
} {
  return splitBotMemoryItems(items);
}

export function filterMobileMemoryItems(
  items: readonly BotMemoryItem[],
  filter: "all" | BotMemoryCategory,
  query: string,
): BotMemoryItem[] {
  const q = query.trim().toLowerCase();
  return items.filter((item) => {
    if (filter !== "all" && item.category !== filter) return false;
    if (!q) return true;
    const catLabel = mobileMemoryCategoryLabel(item.category).toLowerCase();
    return (
      item.content.toLowerCase().includes(q) ||
      item.scope.toLowerCase().includes(q) ||
      catLabel.includes(q)
    );
  });
}

export function buildMobileBotCreateInput(draft: {
  name: string;
  avatar: string;
  description: string;
  systemPrompt: string;
  agent: AgentKind;
  model?: string | null;
  allowCrossWorkspace?: boolean;
}): BotUpsertInput {
  return {
    name: draft.name.trim(),
    avatar: draft.avatar.trim() || "🤖",
    description: draft.description.trim(),
    systemPrompt: draft.systemPrompt.trim(),
    agent: draft.agent,
    accountId: null,
    model: draft.model?.trim() || null,
    effort: null,
    sourceBinding: null,
    customWorkspace: null,
    allowCrossWorkspace: Boolean(draft.allowCrossWorkspace),
    autoMemory: true,
    proactiveNotifications: true,
    feishu: {
      enabled: false,
      domain: "feishu",
      appId: "",
      appSecret: null,
      groupTrigger: "mention",
      streamingCard: true,
      accessPolicy: "admins_only",
      adminUsers: [],
    },
  };
}

export function buildMobileBotUpdateInput(
  bot: PublicBot,
  overrides: Partial<
    Pick<
      BotUpsertInput,
      | "name"
      | "avatar"
      | "description"
      | "systemPrompt"
      | "agent"
      | "model"
      | "effort"
      | "allowCrossWorkspace"
      | "autoMemory"
      | "proactiveNotifications"
    >
  >,
): BotUpsertInput {
  const nextAgent = overrides.agent ?? bot.agent;
  const agentChanged = nextAgent !== bot.agent;
  return {
    name: overrides.name ?? bot.name,
    avatar: overrides.avatar ?? bot.avatar,
    description: overrides.description ?? bot.description,
    systemPrompt: overrides.systemPrompt ?? bot.systemPrompt,
    agent: nextAgent,
    accountId: agentChanged ? null : (bot.accountId ?? null),
    model: overrides.model !== undefined ? overrides.model : (bot.model ?? null),
    effort: overrides.effort !== undefined ? overrides.effort : (bot.effort ?? null),
    sourceBinding: agentChanged ? null : (bot.sourceBinding ?? null),
    customWorkspace: bot.customWorkspace ?? null,
    allowCrossWorkspace: overrides.allowCrossWorkspace ?? bot.allowCrossWorkspace,
    autoMemory: overrides.autoMemory ?? bot.autoMemory,
    proactiveNotifications: overrides.proactiveNotifications ?? bot.proactiveNotifications,
    feishu: {
      enabled: bot.feishu.enabled,
      domain: bot.feishu.domain,
      appId: bot.feishu.appId,
      appSecret: null,
      groupTrigger: bot.feishu.groupTrigger,
      streamingCard: bot.feishu.streamingCard,
      accessPolicy: bot.feishu.accessPolicy,
      adminUsers: bot.feishu.adminUsers,
    },
  };
}

export interface MobileBotToday {
  /** 今天之内到点、还没执行的一次性提醒，按时间升序。 */
  reminders: BotTask[];
  /** 最近的任务结果通知，未读在前，再按时间倒序。 */
  results: BotProactiveNotice[];
  /** 最近更新过的分支话题（派出去的活），按更新时间倒序。 */
  dispatched: BotThread[];
}

const TODAY_RESULT_WINDOW_MS = 48 * 60 * 60_000;
const TODAY_DISPATCH_WINDOW_MS = 24 * 60 * 60_000;

/** 「今天」页只读已有的 Bot 快照，不需要守护进程提供新接口。 */
export function buildMobileBotToday(
  bot: Pick<PublicBot, "tasks" | "notices" | "threads">,
  now = Date.now(),
): MobileBotToday {
  const endOfDay = new Date(now);
  endOfDay.setHours(23, 59, 59, 999);
  const reminders = bot.tasks
    .filter((task) => {
      if (task.kind !== "one_shot" || task.status !== "enabled") return false;
      const due = task.nextRunAt ?? task.runAt;
      return typeof due === "number" && due <= endOfDay.getTime();
    })
    .sort((a, b) => (a.nextRunAt ?? a.runAt ?? 0) - (b.nextRunAt ?? b.runAt ?? 0));
  const results = bot.notices
    .filter((notice) => !notice.read || now - notice.createdAt <= TODAY_RESULT_WINDOW_MS)
    .sort((a, b) => {
      if (a.read !== b.read) return a.read ? 1 : -1;
      return b.createdAt - a.createdAt;
    })
    .slice(0, 6);
  const dispatched = bot.threads
    .filter(
      (thread) =>
        !thread.isPrimary &&
        thread.channel === "desktop" &&
        now - thread.updatedAt <= TODAY_DISPATCH_WINDOW_MS,
    )
    .sort((a, b) => b.updatedAt - a.updatedAt)
    .slice(0, 4);
  return { reminders, results, dispatched };
}

export function mobileBotGreeting(now = Date.now()): string {
  const hour = new Date(now).getHours();
  if (hour < 5) return "夜深了";
  if (hour < 11) return "早上好";
  if (hour < 13) return "中午好";
  if (hour < 18) return "下午好";
  return "晚上好";
}

export function formatMobileClock(ts: number): string {
  const date = new Date(ts);
  const pad = (n: number) => String(n).padStart(2, "0");
  return `${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

/** 今天的显示时刻，昨天及更早的带上日期，避免把旧结果看成今天的。 */
export function formatMobileDayClock(ts: number, now = Date.now()): string {
  const date = new Date(ts);
  const today = new Date(now);
  const startOfToday = new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime();
  if (ts >= startOfToday) return formatMobileClock(ts);
  if (ts >= startOfToday - 24 * 60 * 60_000) return "昨天";
  return `${date.getMonth() + 1}/${date.getDate()}`;
}


/** 一条可以交给 Bot 用的模型源路由，以及会运行它的 Harness。 */
export interface MobileBotSourceOption {
  source: ModelSource;
  route: ModelSourceRoute;
  agent: CodeAgentKind;
  current: boolean;
}

/** 列出 Bot 可用的模型源路由：只取已启用、支持工具调用的路由，并按当前 Harness 选出能跑它的引擎。 */
export function listMobileBotSourceOptions(
  sources: readonly ModelSource[],
  bot: Pick<PublicBot, "agent" | "sourceBinding">,
): MobileBotSourceOption[] {
  const preferred = (CODE_AGENTS as readonly string[]).includes(bot.agent)
    ? (bot.agent as CodeAgentKind)
    : "codex";
  const options: MobileBotSourceOption[] = [];
  for (const source of sources) {
    if (!source.enabled) continue;
    for (const route of source.routes) {
      if (!route.enabled || route.modelCapabilities?.tools === false) continue;
      options.push({
        source,
        route,
        agent: agentForSourceRoute(route, preferred),
        current:
          bot.sourceBinding?.sourceId === source.id && bot.sourceBinding?.routeId === route.id,
      });
    }
  }
  return options;
}

/** 把 Bot 切到一条模型源路由时提交的更新。绑定账号由电脑端的 bind 返回。 */
export function buildMobileBotSourceUpdateInput(
  bot: PublicBot,
  option: Pick<MobileBotSourceOption, "source" | "route" | "agent">,
  boundAccountId: string,
): BotUpsertInput {
  return {
    ...buildMobileBotUpdateInput(bot, {
      agent: option.agent,
      model: option.route.model,
      effort:
        option.route.protocol === "openai_chat_completions"
          ? null
          : (option.route.defaultEffort ?? null),
    }),
    accountId: boundAccountId,
    sourceBinding: {
      sourceId: option.source.id,
      routeId: option.route.id,
      boundAccountId,
    },
  };
}

/** 把 Bot 切回某个 Harness 的订阅账号：清掉模型源绑定、模型和推理强度。 */
export function buildMobileBotHarnessUpdateInput(bot: PublicBot, agent: AgentKind): BotUpsertInput {
  return {
    ...buildMobileBotUpdateInput(bot, { agent, model: null, effort: null }),
    accountId: null,
    sourceBinding: null,
  };
}

/** Bot 当前运行方式的一行说明：Harness 名，走模型源时再带上模型名。 */
export function mobileBotHarnessLabel(bot: Pick<PublicBot, "agent" | "model" | "sourceBinding">): string {
  const harness = MOBILE_BOT_AGENTS.find((item) => item.id === bot.agent)?.label ?? bot.agent;
  if (!bot.sourceBinding) return harness;
  return bot.model ? `${harness} · ${bot.model.split("/").at(-1)}` : `${harness} · API 模型源`;
}
