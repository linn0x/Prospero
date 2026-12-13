import React from "react";
import { act, create, type ReactTestRenderer } from "react-test-renderer";
import { describe, expect, it, vi } from "vitest";
import type { BotThread, PublicBot } from "@prospero/protocol";
import {
  buildMobileBotCreateInput,
  buildMobileBotHarnessUpdateInput,
  buildMobileBotSourceUpdateInput,
  buildMobileBotToday,
  listMobileBotSourceOptions,
  mobileBotHarnessLabel,
  buildMobileBotUpdateInput,
  computeOneShotTimestamp,
  filterMobileMemoryItems,
  formatMobileBotSchedule,
  formatMobileThreadPreview,
  mobileBotWorkingStatus,
  mobileMemoryCategoryLabel,
  resolveOneShotTaskRunAt,
  sortMobileBotThreads,
  splitMobileMemoryItems,
} from "../src/lib/bot-helpers";
import type { HostConnection } from "../src/lib/connection";
import type { ConnStatus } from "../src/lib/store";
import { useMobileBots } from "../src/lib/use-bots";

describe("mobile bot helpers", () => {
  it("formats recurring and one-shot schedules into readable Chinese labels", () => {
    expect(
      formatMobileBotSchedule({
        kind: "cron",
        rrule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0",
        runAt: null,
      }),
    ).toBe("每天 08:00");

    expect(
      formatMobileBotSchedule({
        kind: "heartbeat",
        rrule: "FREQ=HOURLY;INTERVAL=2",
        runAt: null,
      }),
    ).toBe("每 2 小时");

    expect(
      formatMobileBotSchedule({
        kind: "one_shot",
        rrule: null,
        runAt: new Date(2026, 10, 25, 9, 30).getTime(),
      }),
    ).toBe("一次性 · 11/25 09:30");
  });

  it("maps memory categories and splits active vs archived items", () => {
    expect(mobileMemoryCategoryLabel("preference")).toBe("偏好设置");
    expect(mobileMemoryCategoryLabel("profile")).toBe("个人画像");

    const { active, archived } = splitMobileMemoryItems([
      {
        id: "m1",
        category: "preference",
        content: "先给结论",
        scope: "global",
        pinned: true,
        source: "auto",
        archived: false,
        createdAt: 1,
        updatedAt: 1,
      },
      {
        id: "m2",
        category: "fact",
        content: "旧记忆",
        scope: "global",
        pinned: false,
        source: "manual",
        archived: true,
        createdAt: 1,
        updatedAt: 2,
      },
    ]);
    expect(active).toHaveLength(1);
    expect(archived).toHaveLength(1);
  });

  it("builds partial capability toggle payloads without losing Feishu config", () => {
    const bot: PublicBot = {
      id: "master",
      kind: "master",
      name: "Prospero Bot",
      avatar: "⚡",
      description: "个人助理",
      systemPrompt: "Prompt",
      agent: "codex",
      accountId: null,
      model: "gpt-6-astra",
      effort: null,
      sourceBinding: null,
      workspace: "/tmp/ws",
      customWorkspace: null,
      allowCrossWorkspace: true,
      autoMemory: true,
      proactiveNotifications: true,
      feishu: {
        enabled: false,
        domain: "feishu",
        appId: "",
        hasAppSecret: false,
        groupTrigger: "mention",
        streamingCard: true,
        accessPolicy: "everyone",
        adminUsers: [],
      },
      feishuStatus: {
        state: "disabled",
        botName: null,
        botOpenId: null,
        lastConnectedAt: null,
        lastEventAt: null,
        lastError: null,
        recentSenders: [],
      },
      threads: [],
      tasks: [],
      memoryItems: [],
      recentMemoryEvents: [],
      unreadProactiveCount: 0,
      latestProactiveNotice: null,
      notices: [],
      createdAt: 1,
      updatedAt: 1,
    };

    const next = buildMobileBotUpdateInput(bot, {
      autoMemory: false,
      name: "My Assistant",
      avatar: "🧠",
    });
    expect(next.autoMemory).toBe(false);
    expect(next.name).toBe("My Assistant");
    expect(next.avatar).toBe("🧠");
    expect(next.proactiveNotifications).toBe(true);
    expect(next.feishu?.enabled).toBe(false);
  });

  it("builds valid Bot creation payloads, filters memories, and computes one-shot delays", () => {
    const created = buildMobileBotCreateInput({
      name: "调研专家",
      avatar: "🔍",
      description: "深度检索与对比",
      systemPrompt: "先给结论",
      agent: "claude",
      model: "claude-opus",
      allowCrossWorkspace: true,
    });
    expect(created.name).toBe("调研专家");
    expect(created.agent).toBe("claude");
    expect(created.model).toBe("claude-opus");
    expect(created.allowCrossWorkspace).toBe(true);
    expect(created.autoMemory).toBe(true);
    expect(created.feishu?.enabled).toBe(false);

    const items = [
      {
        id: "m1",
        category: "preference" as const,
        content: "用中文先给结论",
        scope: "global" as const,
        pinned: true,
        source: "manual" as const,
        archived: false,
        createdAt: 1,
        updatedAt: 1,
      },
      {
        id: "m2",
        category: "project" as const,
        content: "Prospero Mobile App",
        scope: "global" as const,
        pinned: false,
        source: "auto" as const,
        archived: false,
        createdAt: 1,
        updatedAt: 1,
      },
    ];
    expect(filterMobileMemoryItems(items, "all", "结论")).toHaveLength(1);
    expect(filterMobileMemoryItems(items, "project", "")).toHaveLength(1);
    expect(filterMobileMemoryItems(items, "preference", "项目")).toHaveLength(0);

    const base = new Date(2026, 10, 25, 14, 0, 0).getTime();
    expect(computeOneShotTimestamp("15m", base)).toBe(base + 15 * 60_000);
    expect(computeOneShotTimestamp("1h", base)).toBe(base + 60 * 60_000);
    const tomorrow9 = new Date(computeOneShotTimestamp("tomorrow_9am", base));
    expect(tomorrow9.getDate()).toBe(26);
    expect(tomorrow9.getHours()).toBe(9);
  });

  it("only treats active or waiting statuses as workingStatus", () => {
    expect(mobileBotWorkingStatus("running")).toBe("running");
    expect(mobileBotWorkingStatus("starting")).toBe("starting");
    expect(mobileBotWorkingStatus("waiting_approval")).toBe("waiting_approval");
    expect(mobileBotWorkingStatus("waiting_input")).toBe("waiting_input");
    expect(mobileBotWorkingStatus("idle")).toBeUndefined();
    expect(mobileBotWorkingStatus("completed")).toBeUndefined();
    expect(mobileBotWorkingStatus("done")).toBeUndefined();
    expect(mobileBotWorkingStatus("died")).toBeUndefined();
    expect(mobileBotWorkingStatus(undefined)).toBeUndefined();
  });

  it("defaults new bots to admins_only, clears account/sourceBinding on agent switch, preserves one_shot runAt, and sorts/strips threads", () => {
    const created = buildMobileBotCreateInput({
      name: "安全助手",
      avatar: "🛡️",
      description: "Desc",
      systemPrompt: "Prompt",
      agent: "codex",
    });
    expect(created.feishu?.accessPolicy).toBe("admins_only");

    const boundBot: PublicBot = {
      id: "sub-1",
      kind: "sub",
      name: "Coder",
      avatar: "🤖",
      description: "Desc",
      systemPrompt: "Prompt",
      agent: "codex",
      accountId: "acct-123",
      model: "gpt-6",
      effort: "medium",
      sourceBinding: {
        sourceId: "src-1",
        routeId: "route-1",
        boundAccountId: "acct-123",
      },
      workspace: "/tmp/ws",
      customWorkspace: null,
      allowCrossWorkspace: false,
      autoMemory: true,
      proactiveNotifications: true,
      feishu: {
        enabled: false,
        domain: "feishu",
        appId: "",
        hasAppSecret: false,
        groupTrigger: "mention",
        streamingCard: true,
        accessPolicy: "admins_only",
        adminUsers: [],
      },
      feishuStatus: { state: "disabled", recentSenders: [] },
      threads: [],
      tasks: [],
      memoryItems: [],
      recentMemoryEvents: [],
      unreadProactiveCount: 0,
      notices: [],
      createdAt: 1,
      updatedAt: 1,
    };

    const sameAgentUpdate = buildMobileBotUpdateInput(boundBot, { name: "Renamed" });
    expect(sameAgentUpdate.accountId).toBe("acct-123");
    expect(sameAgentUpdate.sourceBinding).toEqual(boundBot.sourceBinding);

    const switchedAgentUpdate = buildMobileBotUpdateInput(boundBot, { agent: "claude" });
    expect(switchedAgentUpdate.agent).toBe("claude");
    expect(switchedAgentUpdate.accountId).toBeNull();
    expect(switchedAgentUpdate.sourceBinding).toBeNull();

    const preserved = resolveOneShotTaskRunAt(
      { kind: "one_shot", runAt: 1_800_000_000_000 },
      "1h",
      false,
      1_700_000_000_000,
    );
    expect(preserved).toBe(1_800_000_000_000);

    const updatedDelay = resolveOneShotTaskRunAt(
      { kind: "one_shot", runAt: 1_800_000_000_000 },
      "15m",
      true,
      1_700_000_000_000,
    );
    expect(updatedDelay).toBe(1_700_000_000_000 + 15 * 60_000);

    const threads: BotThread[] = [
      {
        id: "t-old",
        botId: "sub-1",
        sessionId: "s-old",
        title: "Old",
        channel: "desktop",
        isPrimary: false,
        unreadCount: 0,
        messageCount: 1,
        createdAt: 1,
        updatedAt: 100,
      },
      {
        id: "t-feishu",
        botId: "sub-1",
        sessionId: "s-feishu",
        title: "Feishu",
        channel: "feishu_group",
        isPrimary: false,
        unreadCount: 2,
        lastMessagePreview:
          "[飞书群聊: 项目群 | 发言人: Alice (管理员)]\n查看进展\n\n<prospero_memory_context>\nhidden\n</prospero_memory_context>",
        messageCount: 4,
        createdAt: 2,
        updatedAt: 300,
      },
      {
        id: "t-primary",
        botId: "sub-1",
        sessionId: "s-primary",
        title: "Primary",
        channel: "desktop",
        isPrimary: true,
        unreadCount: 0,
        messageCount: 2,
        createdAt: 1,
        updatedAt: 50,
      },
    ];
    const sorted = sortMobileBotThreads(threads);
    expect(sorted.map((t) => t.id)).toEqual(["t-primary", "t-feishu", "t-old"]);
    expect(formatMobileThreadPreview(threads[1]!)).toBe("查看进展");
  });

  it("resets mobile bot state when switching hosts and ignores stale async fetches", async () => {
    let resolveHost1!: (value: { ok: boolean; bots: PublicBot[] }) => void;
    const listeners = new Set<(msg: { bots: PublicBot[] }) => void>();
    const makeConn = (botActionImpl: HostConnection["botAction"]): HostConnection =>
      ({
        supportsBots: true,
        botAction: botActionImpl,
        events: {
          on: (_ev: string, fn: (msg: { bots: PublicBot[] }) => void) => {
            listeners.add(fn);
            return () => listeners.delete(fn);
          },
        },
      }) as unknown as HostConnection;

    const conn1 = makeConn(
      () =>
        new Promise((resolve) => {
          resolveHost1 = resolve as typeof resolveHost1;
        }),
    );
    const conn2 = makeConn(
      vi.fn(async () => ({
        type: "bot.result",
        requestId: "r2",
        ok: true,
        bots: [
          {
            ...buildMobileBotCreateInput({
              name: "Host2 Bot",
              avatar: "🚀",
              description: "",
              systemPrompt: "",
              agent: "codex",
            }),
            id: "master",
            kind: "master",
            workspace: "/tmp/h2",
            feishu: {
              enabled: false,
              domain: "feishu",
              appId: "",
              hasAppSecret: false,
              groupTrigger: "mention",
              streamingCard: true,
              accessPolicy: "admins_only",
              adminUsers: [],
            },
            feishuStatus: { state: "disabled", recentSenders: [] },
            threads: [],
            tasks: [],
            memoryItems: [],
            recentMemoryEvents: [],
            unreadProactiveCount: 0,
            notices: [],
            createdAt: 1,
            updatedAt: 1,
          } as PublicBot,
        ],
      })),
    );

    let latest!: ReturnType<typeof useMobileBots>;
    function Harness({ conn, status }: { conn: HostConnection | null; status: ConnStatus }) {
      latest = useMobileBots(conn, status, ["bots.v1"]);
      return null;
    }

    let renderer!: ReactTestRenderer;
    await act(async () => {
      renderer = create(React.createElement(Harness, { conn: conn1, status: "connected" }));
    });
    expect(latest.loading).toBe(true);

    // Switch host before conn1 resolves: bots must reset and stale conn1 result must be ignored.
    await act(async () => {
      renderer.update(React.createElement(Harness, { conn: conn2, status: "connected" }));
      await Promise.resolve();
    });
    expect(latest.bots.map((b) => b.name)).toEqual(["Host2 Bot"]);

    await act(async () => {
      resolveHost1({
        ok: true,
        bots: [{ ...latest.bots[0]!, name: "Stale Host1 Bot" }],
      });
      await Promise.resolve();
    });
    expect(latest.bots.map((b) => b.name)).toEqual(["Host2 Bot"]);
  });
});

describe("mobile bot today page", () => {
  const now = new Date(2026, 11, 13, 9, 41).getTime();
  const task = (patch: Record<string, unknown>) =>
    ({ id: "t", botId: "master", name: "n", kind: "one_shot", status: "enabled", ...patch }) as never;
  const notice = (patch: Record<string, unknown>) =>
    ({ id: "n", botId: "master", threadId: "th", title: "t", summary: "s", read: true, createdAt: now, ...patch }) as never;
  const thread = (patch: Record<string, unknown>) =>
    ({ id: "th", isPrimary: false, channel: "desktop", updatedAt: now, ...patch }) as never;

  it("only surfaces today's pending one-shot reminders, soonest first", () => {
    const today = buildMobileBotToday(
      {
        tasks: [
          task({ id: "late", runAt: now + 5 * 3_600_000 }),
          task({ id: "soon", nextRunAt: now + 600_000 }),
          task({ id: "tomorrow", runAt: now + 30 * 3_600_000 }),
          task({ id: "cron", kind: "cron", nextRunAt: now + 600_000 }),
          task({ id: "done", status: "completed", runAt: now + 600_000 }),
        ],
        notices: [],
        threads: [],
      },
      now,
    );
    expect(today.reminders.map((item) => item.id)).toEqual(["soon", "late"]);
  });

  it("puts unread results first and drops read ones older than two days", () => {
    const today = buildMobileBotToday(
      {
        tasks: [],
        notices: [
          notice({ id: "read-new", createdAt: now - 3_600_000 }),
          notice({ id: "read-old", createdAt: now - 72 * 3_600_000 }),
          notice({ id: "unread-old", read: false, createdAt: now - 72 * 3_600_000 }),
        ],
        threads: [],
      },
      now,
    );
    expect(today.results.map((item) => item.id)).toEqual(["unread-old", "read-new"]);
  });

  it("lists recently active side chats as dispatched work, excluding primary and Feishu threads", () => {
    const today = buildMobileBotToday(
      {
        tasks: [],
        notices: [],
        threads: [
          thread({ id: "primary", isPrimary: true }),
          thread({ id: "feishu", channel: "feishu_group" }),
          thread({ id: "stale", updatedAt: now - 48 * 3_600_000 }),
          thread({ id: "fresh", updatedAt: now - 60_000 }),
        ],
      },
      now,
    );
    expect(today.dispatched.map((item) => item.id)).toEqual(["fresh"]);
  });
});

describe("Bot 的 Harness 与模型源", () => {
  const bot = {
    id: "master",
    name: "Prospero",
    avatar: "⚡",
    description: "",
    systemPrompt: "",
    agent: "codex",
    accountId: null,
    model: "gpt-x",
    effort: "high",
    sourceBinding: null,
    customWorkspace: null,
    allowCrossWorkspace: false,
    autoMemory: true,
    proactiveNotifications: true,
    feishu: { enabled: false, domain: "feishu", appId: "", adminUsers: [] },
  } as unknown as PublicBot;
  const route = (id: string, protocol: string, extra: object = {}) => ({
    id,
    name: id,
    model: `vendor/${id}`,
    protocol,
    enabled: true,
    credentialId: "c1",
    ...extra,
  });
  const sources = [
    {
      id: "s1",
      name: "自建",
      revision: 3,
      enabled: true,
      routes: [
        route("sonnet", "anthropic", { defaultEffort: "medium" }),
        route("chat", "openai_chat_completions", { defaultEffort: "low" }),
        route("off", "anthropic", { enabled: false }),
        route("notools", "anthropic", { modelCapabilities: { tools: false } }),
      ],
    },
    { id: "s2", name: "停用", revision: 1, enabled: false, routes: [route("x", "anthropic")] },
  ] as never;

  it("只列出已启用且支持工具的路由，并选出能运行它的 Harness", () => {
    const options = listMobileBotSourceOptions(sources, bot);
    expect(options.map((item) => [item.route.id, item.agent, item.current])).toEqual([
      ["sonnet", "claude", false],
      ["chat", "codex", false],
    ]);
    const bound = { ...bot, sourceBinding: { sourceId: "s1", routeId: "chat", boundAccountId: "a" } };
    expect(listMobileBotSourceOptions(sources, bound).map((item) => item.current)).toEqual([false, true]);
  });

  it("切到模型源时带上绑定账号、模型和路由，切回 Harness 时全部清掉", () => {
    const [sonnet, chat] = listMobileBotSourceOptions(sources, bot);
    const input = buildMobileBotSourceUpdateInput(bot, sonnet!, "acct-1");
    expect(input).toMatchObject({
      agent: "claude",
      accountId: "acct-1",
      model: "vendor/sonnet",
      effort: "medium",
      sourceBinding: { sourceId: "s1", routeId: "sonnet", boundAccountId: "acct-1" },
    });
    // Chat Completions 路由不带推理强度。
    expect(buildMobileBotSourceUpdateInput(bot, chat!, "acct-2").effort).toBeNull();

    const bound = { ...bot, accountId: "acct-1", sourceBinding: input.sourceBinding } as PublicBot;
    expect(buildMobileBotHarnessUpdateInput(bound, "codex")).toMatchObject({
      agent: "codex",
      accountId: null,
      model: null,
      effort: null,
      sourceBinding: null,
    });
    expect(mobileBotHarnessLabel(bot)).toBe("Codex");
    expect(mobileBotHarnessLabel({ agent: "claude", model: "vendor/sonnet", sourceBinding: input.sourceBinding })).toBe(
      "Claude Code · sonnet",
    );
  });
});
