import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { DesktopSnapshot, PublicBot } from "../src/shared/types";

beforeEach(() => {
  vi.stubGlobal("window", { prospero: {} });
});

afterEach(() => {
  vi.unstubAllGlobals();
});

vi.mock("../src/renderer/src/locale", () => ({
  useLocale: () => ({
    language: "zh" as const,
    t: (zh: string) => zh,
    status: (s: string) => s,
  }),
}));

vi.mock("@/components/ui/dialog", () => ({
  Dialog: ({ open, children }: { open?: boolean; children?: React.ReactNode }) =>
    open ? React.createElement("div", { "data-mock-dialog": "open" }, children) : null,
  DialogContent: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("div", { "data-mock-dialog-content": "true" }, children),
  DialogTitle: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("h2", null, children),
  DialogDescription: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("p", null, children),
}));

import { BotEditorDialog } from "../src/renderer/src/bots/BotEditorDialog";
import { BotInspectorSheet } from "../src/renderer/src/bots/BotInspectorSheet";

const snapshot: DesktopSnapshot = {
  daemon: {
    running: true,
    starting: false,
    managed: true,
    sessions: [],
    capabilities: ["bots.v1", "model.sources.v1"],
  },
  projects: [],
  projectAliases: {},
  pinnedProjectPaths: [],
  pinnedSessionIds: [],
  archivedSessionIds: [],
  unreadSessionIds: [],
  workflowTemplates: [],
  devices: [],
  accounts: [],
  orchestration: { runs: [], tasks: [], dispatches: [], gates: [], messages: [], worktreeAssets: [] },
  logs: "",
  settings: {
    startDaemonOnLaunch: true,
    daemonBackend: "rust",
    fullAccessPermission: false,
    minimizeToTray: true,
    launchAtLogin: false,
    theme: "system",
    workspaceSort: "recent",
    terminalFontFamily: "JetBrains Mono",
    terminalFontSize: 13,
    uiFontFamily: "",
    daemonBind: "127.0.0.1",
  },
};

const bot: PublicBot = {
  id: "bot-sub",
  kind: "sub",
  name: "飞书助手",
  avatar: "💬",
  description: "专注飞书频道响应",
  systemPrompt: "简洁回应",
  agent: "codex",
  accountId: null,
  model: "gpt-6-astra",
  effort: null,
  sourceBinding: null,
  workspace: "/tmp/bots/bot-sub/workspace",
  customWorkspace: null,
  allowCrossWorkspace: false,
  autoMemory: true,
  proactiveNotifications: true,
  feishu: {
    enabled: true,
    domain: "feishu",
    appId: "cli_test_app",
    hasAppSecret: true,
    groupTrigger: "mention",
    streamingCard: true,
    accessPolicy: "admins_only",
    adminUsers: [{ openId: "ou_owner_1", name: "管理员" }],
  },
  feishuStatus: {
    state: "connected",
    botName: "飞书助手",
    botOpenId: "ou_bot_1",
    lastConnectedAt: 1000,
    lastEventAt: 2000,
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

describe("BotEditorDialog & BotInspectorSheet open rendering", () => {
  it("opens BotEditorDialog directly onto the requested initialSection", () => {
    const feishuHtml = renderToStaticMarkup(
      <BotEditorDialog
        open
        bot={bot}
        liveBot={bot}
        initialSection="feishu"
        snapshot={snapshot}
        onOpenChange={() => {}}
        onSaved={() => {}}
      />,
    );
    expect(feishuHtml).toContain("启用飞书 Bot 长连接 IM");
    expect(feishuHtml).toContain("已保存密钥（留空保持不变）");

    const accessHtml = renderToStaticMarkup(
      <BotEditorDialog
        open
        bot={bot}
        liveBot={bot}
        initialSection="access"
        snapshot={snapshot}
        onOpenChange={() => {}}
        onSaved={() => {}}
      />,
    );
    expect(accessHtml).toContain("访问权限策略");
    expect(accessHtml).toContain("修改将在点击保存后生效");
  });

  it("renders BotInspectorSheet open onto Feishu access tab with live ACL mode", () => {
    const html = renderToStaticMarkup(
      <BotInspectorSheet
        open
        bot={bot}
        initialTab="access"
        onOpenChange={() => {}}
        onEditBot={() => {}}
      />,
    );
    expect(html).toContain("飞书助手");
    expect(html).toContain("管理员白名单 (1)");
    expect(html).toContain("切换后立即生效");
    expect(html).toContain("修改凭据");
  });
});
