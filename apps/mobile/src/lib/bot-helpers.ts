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
  type BotOneShotDelayId,
} from "@prospero/protocol";
import type {
  AgentKind,
  BotMemoryCategory,
  BotMemoryItem,
  BotTask,
  BotThread,
  BotUpsertInput,
  PublicBot,
  SessionStatus,
} from "@prospero/protocol";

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
