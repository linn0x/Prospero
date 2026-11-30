import type {
  BotMemoryCategory,
  BotMemoryItem,
  BotTask,
} from "./rust-daemon.js";

export type BotTranslate = (zh: string, en: string) => string;

const defaultTranslate: BotTranslate = (zh) => zh;

export const BOT_AVATAR_PRESETS = ["⚡", "🤖", "🔍", "🛠️", "📊", "💬", "🧠", "🚀"] as const;

export const BOT_MEMORY_CATEGORIES: ReadonlyArray<{
  value: BotMemoryCategory;
  zh: string;
  en: string;
}> = [
  { value: "profile", zh: "个人画像", en: "Profile" },
  { value: "preference", zh: "偏好设置", en: "Preference" },
  { value: "habit", zh: "日常习惯", en: "Habit" },
  { value: "project", zh: "长期项目", en: "Project" },
  { value: "rule", zh: "行为规则", en: "Rule" },
  { value: "fact", zh: "重要事实", en: "Fact" },
];

export const BOT_ROLE_PRESETS: ReadonlyArray<{
  id: string;
  label: string;
  labelEn: string;
  avatar: string;
  description: string;
  descriptionEn: string;
  systemPrompt: string;
  allowCrossWorkspace: boolean;
}> = [
  {
    id: "research",
    label: "深度调研",
    labelEn: "Deep Research",
    avatar: "🔍",
    description: "信息搜集、技术对比与结构化简报",
    descriptionEn: "Research synthesis, comparisons, and structured briefings",
    systemPrompt:
      "你是一位严谨的研究分析助理。回答先给核心结论与行动建议，再附关键依据、边界条件与风险提示。",
    allowCrossWorkspace: false,
  },
  {
    id: "advisor",
    label: "思考幕僚",
    labelEn: "Strategic Advisor",
    avatar: "🧠",
    description: "方案推演、写作润色、复杂问题拆解与决策分析",
    descriptionEn: "Planning, decision analysis, writing polish, and deep synthesis",
    systemPrompt:
      "你是一位敏锐的思考幕僚与写作搭档，擅长拆解复杂问题、权衡利弊并给出清晰可执行的建议。",
    allowCrossWorkspace: true,
  },
  {
    id: "feishu-assistant",
    label: "飞书助理",
    labelEn: "Feishu Assistant",
    avatar: "💬",
    description: "面向飞书私聊与群聊的轻量高效个人助理",
    descriptionEn: "Lightweight assistant tailored for Feishu DM and group chats",
    systemPrompt:
      "你通过飞书 IM 为用户提供日常协助。回复精炼清晰、善用 Markdown 列表与要点，主动将重要偏好记录到长期记忆。",
    allowCrossWorkspace: false,
  },
];

export const BOT_SCHEDULE_PRESETS: ReadonlyArray<{
  id: string;
  label: string;
  labelEn: string;
  rrule: string;
}> = [
  { id: "daily8", label: "每天 08:00", labelEn: "Daily 08:00", rrule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0" },
  { id: "hourly", label: "每小时", labelEn: "Hourly", rrule: "FREQ=HOURLY;INTERVAL=1" },
  { id: "weekly1", label: "每周一 09:00", labelEn: "Mon 09:00", rrule: "FREQ=WEEKLY;BYDAY=MO;BYHOUR=9;BYMINUTE=0" },
];

export type BotOneShotDelayId = "15m" | "1h" | "3h" | "tomorrow_9am";

export const BOT_ONESHOT_DELAYS: ReadonlyArray<{
  id: BotOneShotDelayId;
  label: string;
  labelEn: string;
}> = [
  { id: "15m", label: "15 分钟后", labelEn: "In 15m" },
  { id: "1h", label: "1 小时后", labelEn: "In 1h" },
  { id: "3h", label: "3 小时后", labelEn: "In 3h" },
  { id: "tomorrow_9am", label: "明天 09:00", labelEn: "Tomorrow 09:00" },
];

export function computeBotOneShotTimestamp(
  preset: BotOneShotDelayId,
  now = Date.now(),
): number {
  if (preset === "15m") return now + 15 * 60_000;
  if (preset === "1h") return now + 60 * 60_000;
  if (preset === "3h") return now + 3 * 60 * 60_000;
  const target = new Date(now);
  target.setDate(target.getDate() + 1);
  target.setHours(9, 0, 0, 0);
  return target.getTime();
}

export function botMemoryCategoryLabel(
  category: BotMemoryCategory,
  t: BotTranslate = defaultTranslate,
): string {
  const found = BOT_MEMORY_CATEGORIES.find((item) => item.value === category);
  return found ? t(found.zh, found.en) : category;
}

export function formatBotScheduleSummary(
  task: Pick<BotTask, "kind" | "rrule" | "runAt">,
  t: BotTranslate = defaultTranslate,
): string {
  if (task.kind === "one_shot") {
    if (!task.runAt) return t("一次性提醒", "One-time reminder");
    const date = new Date(task.runAt);
    if (Number.isNaN(date.getTime())) return t("一次性提醒", "One-time reminder");
    const pad = (n: number) => String(n).padStart(2, "0");
    return t(
      `一次性 · ${date.getMonth() + 1}/${date.getDate()} ${pad(date.getHours())}:${pad(date.getMinutes())}`,
      `Once · ${date.getMonth() + 1}/${date.getDate()} ${pad(date.getHours())}:${pad(date.getMinutes())}`,
    );
  }
  const raw = (task.rrule ?? "").trim().toUpperCase();
  if (!raw) return t("周期调度", "Recurring");
  const parts = Object.fromEntries(
    raw
      .split(";")
      .map((seg) => seg.split("=", 2))
      .filter((pair): pair is [string, string] => pair.length === 2),
  );
  const freq = parts["FREQ"];
  const interval = Math.max(1, Number.parseInt(parts["INTERVAL"] ?? "1", 10) || 1);
  const hour = parts["BYHOUR"] !== undefined ? parts["BYHOUR"].padStart(2, "0") : undefined;
  const minute = parts["BYMINUTE"] !== undefined ? parts["BYMINUTE"].padStart(2, "0") : "00";
  const timeSuffix = hour !== undefined ? ` ${hour}:${minute}` : "";
  if (freq === "DAILY") {
    return interval === 1
      ? t(`每天${timeSuffix}`, `Daily${timeSuffix}`)
      : t(`每 ${interval} 天${timeSuffix}`, `Every ${interval} days${timeSuffix}`);
  }
  if (freq === "HOURLY") {
    return interval === 1
      ? t("每小时", "Every hour")
      : t(`每 ${interval} 小时`, `Every ${interval} hours`);
  }
  if (freq === "MINUTELY") {
    return t(`每 ${interval} 分钟`, `Every ${interval} min`);
  }
  if (freq === "WEEKLY") {
    const days = parts["BYDAY"] ? ` (${parts["BYDAY"]})` : "";
    return interval === 1
      ? t(`每周${days}${timeSuffix}`, `Weekly${days}${timeSuffix}`)
      : t(`每 ${interval} 周${days}${timeSuffix}`, `Every ${interval}w${days}${timeSuffix}`);
  }
  return raw;
}

export function formatBotNextRunRelative(
  ts: number | null | undefined,
  t: BotTranslate = defaultTranslate,
  now = Date.now(),
): string {
  if (!ts || !Number.isFinite(ts)) return t("未排期", "Unscheduled");
  const deltaMin = Math.round((ts - now) / 60_000);
  if (deltaMin <= 0) return t("即将执行", "Due now");
  if (deltaMin < 60) return t(`${deltaMin} 分钟后`, `In ${deltaMin}m`);
  const hours = Math.floor(deltaMin / 60);
  if (hours < 24) return t(`${hours} 小时后`, `In ${hours}h`);
  const days = Math.floor(hours / 24);
  return t(`${days} 天后`, `In ${days}d`);
}

export function splitBotMemoryItems(items: readonly BotMemoryItem[]): {
  active: BotMemoryItem[];
  archived: BotMemoryItem[];
} {
  const active: BotMemoryItem[] = [];
  const archived: BotMemoryItem[] = [];
  for (const item of items) {
    if (item.archived) archived.push(item);
    else active.push(item);
  }
  return { active, archived };
}

export function stripInjectedMemoryContext(raw: string): string {
  return raw.replace(/\n*<prospero_memory_context>[\s\S]*?(?:<\/prospero_memory_context>|$)\s*/g, "").trim();
}

export interface ParsedFeishuPromptHeader {
  channel?: "feishu_group" | "feishu_p2p";
  chatName?: string;
  senderName?: string;
  role?: "admin" | "member";
  roleLabel?: string;
  body: string;
}

export function parseFeishuPromptHeader(raw: string): ParsedFeishuPromptHeader {
  const cleaned = stripInjectedMemoryContext(raw);
  const newlineIdx = cleaned.indexOf("\n");
  const firstLine = (newlineIdx >= 0 ? cleaned.slice(0, newlineIdx) : cleaned).trim();
  const rest = newlineIdx >= 0 ? cleaned.slice(newlineIdx + 1).trim() : "";

  const groupMatch =
    /^\[飞书群聊:\s*(.+?)\s*\|\s*发言人:\s*(.+?)(?:\s*\(([^()]+)\))?\]$/.exec(firstLine);
  if (groupMatch) {
    const roleLabel = groupMatch[3]?.trim() || undefined;
    return {
      channel: "feishu_group",
      chatName: groupMatch[1]?.trim() ?? "",
      senderName: groupMatch[2]?.trim() ?? "",
      ...(roleLabel
        ? { role: roleLabel === "管理员" ? ("admin" as const) : ("member" as const), roleLabel }
        : {}),
      body: rest,
    };
  }

  const p2pMatch =
    /^\[飞书私聊\s*\|\s*发言人:\s*(.+?)(?:\s*\(([^()]+)\))?\]$/.exec(firstLine);
  if (p2pMatch) {
    const roleLabel = p2pMatch[2]?.trim() || undefined;
    return {
      channel: "feishu_p2p",
      senderName: p2pMatch[1]?.trim() ?? "",
      ...(roleLabel
        ? { role: roleLabel === "管理员" ? ("admin" as const) : ("member" as const), roleLabel }
        : {}),
      body: rest,
    };
  }

  return { body: cleaned };
}
