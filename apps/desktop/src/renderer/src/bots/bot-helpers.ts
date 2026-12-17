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

// Keep the actual task name intact for editing, matching and dispatch.
export function taskLabel(name: string): string {
  return name.replace(/^工作提醒 · [a-f0-9]{12}$/, "工作提醒");
}

export function reminderTitle(title: string): string | undefined {
  const name = /^⏰\s+(.+)$/.exec(title)?.[1];
  return name ? taskLabel(name) : undefined;
}

// Only fold the daemon envelope in a matching scheduled desktop thread.
// Do not interpret quoted task prompts from users or Feishu as system messages.
export function taskInstruction(body: string, threadTitle?: string): string | undefined {
  const match = /^\[后台任务: ([^\r\n]+)\]\r?\n([\s\S]+)$/.exec(body);
  if (!match || !threadTitle?.startsWith("⏰ ")) return;
  const name = Array.from(match[1] ?? "");
  const title = name.slice(0, 28).join("") + (name.length > 28 ? "…" : "");
  return title === threadTitle.slice(2) ? match[2] : undefined;
}

export function formatRelativeTime(
  ts: number,
  t: (zh: string, en: string) => string,
): string {
  if (!Number.isFinite(ts) || ts <= 0) return "";
  const deltaSec = Math.max(0, Math.floor((Date.now() - ts) / 1000));
  if (deltaSec < 60) return t("刚刚", "Just now");
  const deltaMin = Math.floor(deltaSec / 60);
  if (deltaMin < 60) return t(`${deltaMin}分钟前`, `${deltaMin}m`);
  const date = new Date(ts);
  const now = new Date();
  const sameDay =
    date.getFullYear() === now.getFullYear() &&
    date.getMonth() === now.getMonth() &&
    date.getDate() === now.getDate();
  if (sameDay) {
    return `${String(date.getHours()).padStart(2, "0")}:${String(date.getMinutes()).padStart(2, "0")}`;
  }
  return `${date.getMonth() + 1}/${date.getDate()}`;
}
