import {
  BOT_MEMORY_CATEGORIES,
  botMemoryCategoryLabel,
  formatBotNextRunRelative,
  formatBotScheduleSummary as formatProtocolBotScheduleSummary,
  splitBotMemoryItems,
} from "@prospero/protocol";
import type {
  BotMemoryCategory,
  BotMemoryItem,
  BotTask,
  BotUpsertInput,
  PublicBot,
} from "../../../shared/types";

export const MEMORY_CATEGORY_OPTIONS = BOT_MEMORY_CATEGORIES;

export function memoryCategoryLabel(
  category: BotMemoryCategory,
  t: (zh: string, en: string) => string,
): string {
  return botMemoryCategoryLabel(category, t);
}

export function formatBotScheduleSummary(
  task: Pick<BotTask, "kind" | "rrule" | "runAt">,
  t: (zh: string, en: string) => string,
): string {
  return formatProtocolBotScheduleSummary(task, t);
}

export function formatNextRunRelative(
  ts: number | null | undefined,
  t: (zh: string, en: string) => string,
): string {
  return formatBotNextRunRelative(ts, t);
}

export function splitMemoryItems(items: readonly BotMemoryItem[]): {
  active: BotMemoryItem[];
  archived: BotMemoryItem[];
} {
  return splitBotMemoryItems(items);
}

export function buildBotUpdateInput(
  bot: PublicBot,
  overrides: Partial<Pick<BotUpsertInput, "autoMemory" | "proactiveNotifications" | "allowCrossWorkspace">>,
): BotUpsertInput {
  return {
    name: bot.name,
    avatar: bot.avatar,
    description: bot.description,
    systemPrompt: bot.systemPrompt,
    agent: bot.agent,
    accountId: bot.accountId ?? null,
    model: bot.model ?? null,
    effort: bot.effort ?? null,
    sourceBinding: bot.sourceBinding ?? null,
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
