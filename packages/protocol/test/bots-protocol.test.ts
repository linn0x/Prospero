import { describe, expect, it } from "vitest";
import {
  BOT_ROLE_PRESETS,
  C2SBotActionSchema,
  S2CBotResultSchema,
  S2CBotsChangedSchema,
  computeBotOneShotTimestamp,
  formatBotNextRunRelative,
  formatBotScheduleSummary,
  parseFeishuPromptHeader,
  splitBotMemoryItems,
  stripInjectedMemoryContext,
} from "../src/index.js";

const sampleBot = {
  id: "master-bot",
  kind: "master" as const,
  name: "Prospero Bot",
  avatar: "⚡",
  description: "Main",
  systemPrompt: "Helpful",
  agent: "codex" as const,
  workspace: "/tmp/bot",
  allowCrossWorkspace: true,
  autoMemory: true,
  proactiveNotifications: true,
  feishu: {
    enabled: false,
    domain: "feishu" as const,
    appId: "",
    hasAppSecret: false,
    groupTrigger: "mention" as const,
    streamingCard: true,
    accessPolicy: "admins_only" as const,
    adminUsers: [],
  },
  feishuStatus: {
    state: "disabled" as const,
    recentSenders: [],
  },
  threads: [
    {
      id: "thr-1",
      botId: "master-bot",
      sessionId: "sess-1",
      title: "主对话",
      channel: "desktop" as const,
      isPrimary: true,
      unreadCount: 0,
    },
  ],
  tasks: [
    {
      id: "task-1",
      botId: "master-bot",
      name: "Daily brief",
      prompt: "Summarize",
      kind: "cron" as const,
      status: "enabled" as const,
      rrule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0",
    },
  ],
  memoryItems: [
    {
      id: "mem-1",
      category: "preference" as const,
      content: "Concise replies",
      scope: "global" as const,
      pinned: true,
      source: "manual" as const,
      archived: false,
    },
    {
      id: "mem-2",
      category: "fact" as const,
      content: "Old item",
      scope: "global" as const,
      pinned: false,
      source: "auto" as const,
      archived: true,
    },
  ],
};

describe("protocol bot schemas and helpers", () => {
  it("validates discriminated BotAction payloads including null-clearing task.update", () => {
    const validList = C2SBotActionSchema.safeParse({
      type: "bot.action",
      requestId: "req-1",
      action: { kind: "list" },
    });
    expect(validList.success).toBe(true);

    const validTaskUpdate = C2SBotActionSchema.safeParse({
      type: "bot.action",
      requestId: "req-2",
      action: {
        kind: "task.update",
        botId: "master-bot",
        taskId: "task-1",
        input: {
          rrule: null,
          runAt: null,
          notifyFeishuChatId: null,
        },
      },
    });
    expect(validTaskUpdate.success).toBe(true);

    const invalidAction = C2SBotActionSchema.safeParse({
      type: "bot.action",
      requestId: "req-3",
      action: { kind: "unknown.op" },
    });
    expect(invalidAction.success).toBe(false);

    const missingBotId = C2SBotActionSchema.safeParse({
      type: "bot.action",
      requestId: "req-4",
      action: { kind: "memory.item.delete", itemId: "mem-1" },
    });
    expect(missingBotId.success).toBe(false);
  });

  it("validates structured S2CBotResultSchema and S2CBotsChangedSchema", () => {
    const changedOk = S2CBotsChangedSchema.safeParse({
      type: "bots.changed",
      bots: [sampleBot],
    });
    expect(changedOk.success).toBe(true);

    const changedBad = S2CBotsChangedSchema.safeParse({
      type: "bots.changed",
      bots: [{ id: "broken-bot" }],
    });
    expect(changedBad.success).toBe(false);

    const resultOk = S2CBotResultSchema.safeParse({
      type: "bot.result",
      requestId: "req-5",
      ok: true,
      bots: [sampleBot],
    });
    expect(resultOk.success).toBe(true);
  });

  it("parses Feishu headers, strips memory context, and formats schedules", () => {
    const raw =
      "[飞书群聊: 核心研发群 | 发言人: Alice (管理员)]\n查看构建状态\n\n<prospero_memory_context>\nsecret\n</prospero_memory_context>";
    expect(stripInjectedMemoryContext(raw)).toBe(
      "[飞书群聊: 核心研发群 | 发言人: Alice (管理员)]\n查看构建状态",
    );
    expect(parseFeishuPromptHeader(raw)).toEqual({
      channel: "feishu_group",
      chatName: "核心研发群",
      senderName: "Alice",
      role: "admin",
      roleLabel: "管理员",
      body: "查看构建状态",
    });
    expect(
      parseFeishuPromptHeader("[飞书私聊 | 发言人: Bob (普通成员)]\n你好"),
    ).toEqual({
      channel: "feishu_p2p",
      senderName: "Bob",
      role: "member",
      roleLabel: "普通成员",
      body: "你好",
    });

    expect(
      formatBotScheduleSummary(
        { kind: "cron", rrule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0", runAt: null },
        (zh) => zh,
      ),
    ).toBe("每天 08:00");
    expect(formatBotNextRunRelative(1_000 + 30 * 60_000, (zh) => zh, 1_000)).toBe(
      "30 分钟后",
    );

    const { active, archived } = splitBotMemoryItems(sampleBot.memoryItems as never);
    expect(active.map((i) => i.id)).toEqual(["mem-1"]);
    expect(archived.map((i) => i.id)).toEqual(["mem-2"]);
    expect(BOT_ROLE_PRESETS.length).toBe(3);
    expect(computeBotOneShotTimestamp("15m", 10_000)).toBe(10_000 + 15 * 60_000);
  });
});
