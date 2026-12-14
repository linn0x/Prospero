import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import React from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, describe, expect, it, vi } from "vitest";
import type {
  DesktopSnapshot,
  SwarmDetail,
  SwarmMember,
  SwarmSummary,
} from "../src/shared/types";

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
  DialogHeader: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("div", null, children),
  DialogFooter: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("div", null, children),
  DialogTitle: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("h2", null, children),
  DialogDescription: ({ children }: { children?: React.ReactNode }) =>
    React.createElement("p", null, children),
}));

import {
  SwarmKillConfirmDialog,
  SwarmModelSwitchDialog,
  SwarmRoster,
} from "../src/renderer/src/swarm/SwarmRoster";
import { SwarmOverview } from "../src/renderer/src/swarm/SwarmOverview";
import {
  SwarmBoard,
  buildMentionCandidates,
  findActiveMentionQuery,
} from "../src/renderer/src/swarm/SwarmBoard";
import { SwarmMemberInspector } from "../src/renderer/src/swarm/SwarmMemberInspector";
import {
  SwarmModePane,
  SwarmWarningBanner,
} from "../src/renderer/src/swarm/SwarmModePane";
import { NewSwarmDialog } from "../src/renderer/src/swarm/NewSwarmDialog";
import { AddWorkerDialog } from "../src/renderer/src/swarm/AddWorkerDialog";
import { SwarmBlackboard } from "../src/renderer/src/swarm/SwarmBlackboard";
import { SwarmDockPane } from "../src/renderer/src/swarm/SwarmDockPane";
import { WorkspaceTabs } from "../src/renderer/src/app-shell/WorkspaceTabs";
import { ContextTabs } from "../src/renderer/src/workspace/ContextTabs";
import { DOCK_TOOLS } from "../src/renderer/src/workspace/dock-state";

afterEach(() => {
  vi.unstubAllGlobals();
});

const baseSnapshot: DesktopSnapshot = {
  daemon: {
    running: true,
    starting: false,
    managed: true,
    sessions: [],
    capabilities: ["swarm.v1", "bots.v1", "model.sources.v1"],
  },
  projects: ["/Users/demo/Prospero"],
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

const sampleSummary: SwarmSummary = {
  id: "swarm-1",
  title: "Desktop Swarm UI",
  goal: "Build first-class Desktop Swarm workbench",
  workspace: "/Users/demo/Prospero",
  status: "active",
  coordinatorSessionId: "sess-coord",
  memberCount: 4,
  workingCount: 2,
  waitingCount: 1,
  postCount: 3,
  latestPostPreview: "@coordinator [done] Roster and Board ready",
  createdAt: 1_700_000_000_000,
  updatedAt: 1_700_000_100_000,
};

const sampleMembers: SwarmMember[] = [
  {
    swarmId: "swarm-1",
    name: "coordinator",
    role: "coordinator",
    addedBy: "user",
    sessionId: "sess-coord",
    agent: "claude",
    model: "claude-opus-4-6",
    workspaceMode: "inherit",
    workspacePath: "/Users/demo/Prospero",
    channels: ["main"],
    state: "working",
    lastSeenSeq: 3,
    createdAt: 1,
    updatedAt: 2,
  },
  {
    swarmId: "swarm-1",
    name: "shard-1",
    role: "worker",
    addedBy: "coordinator",
    groupName: "shard",
    sessionId: "sess-shard-1",
    agent: "codex",
    model: "gpt-5.4",
    workspaceMode: "share",
    workspacePath: "/Users/demo/Prospero/.worktrees/shard-1",
    worktreeAssetId: "wt-1",
    channels: ["main", "ui"],
    state: "working",
    wakeMode: "anything",
    parkedSinceSeq: 2,
    lastSeenSeq: 3,
    lastPostSeq: 2,
    createdAt: 2,
    updatedAt: 3,
  },
  {
    swarmId: "swarm-1",
    name: "verifier",
    role: "worker",
    addedBy: "coordinator",
    sessionId: "sess-verifier",
    agent: "agy",
    model: "gemini-2.5-pro",
    workspaceMode: "branch",
    workspacePath: "/Users/demo/Prospero/.worktrees/verifier",
    channels: ["main"],
    state: "waiting",
    lastSeenSeq: 2,
    pendingPermissions: 1,
    createdAt: 3,
    updatedAt: 4,
  },
  {
    swarmId: "swarm-1",
    name: "retired-worker",
    role: "worker",
    addedBy: "coordinator",
    sessionId: "sess-retired",
    agent: "codex",
    model: "gpt-5.3",
    workspaceMode: "inherit",
    workspacePath: "/Users/demo/Prospero",
    channels: ["main"],
    state: "killed",
    lastSeenSeq: 1,
    createdAt: 1,
    updatedAt: 2,
    killedAt: 5,
  },
];

const sampleDetail: SwarmDetail = {
  swarm: sampleSummary,
  overview: {
    goalTitle: "Swarm Mode Workbench",
    goalLine: "Deliver Roster, Overview, Board, and Inspector",
    tasks: {
      "task-ui": "Implement SwarmModePane and subviews",
      "task-qa": "Verify light and dark contrast",
    },
    threads: [
      {
        id: "ui-thread",
        title: "Desktop UI",
        goal: "Build 3-pane Liquid Glass Swarm workbench",
        tasks: ["task-ui"],
      },
    ],
  },
  channels: [
    {
      swarmId: "swarm-1",
      name: "main",
      topic: "Main coordination",
      createdBy: "coordinator",
      archived: false,
      subscriberCount: 3,
      createdAt: 1,
    },
    {
      swarmId: "swarm-1",
      name: "ui",
      topic: "Frontend design & screenshots",
      createdBy: "coordinator",
      archived: false,
      subscriberCount: 2,
      createdAt: 2,
    },
  ],
  members: sampleMembers,
  posts: [
    {
      swarmId: "swarm-1",
      seq: 1,
      channel: "main",
      author: "coordinator",
      kind: "brief",
      body: "@shard-1 Own SwarmModePane in @#ui",
      mentions: ["shard-1"],
      screenshots: [],
      createdAt: 1000,
    },
    {
      swarmId: "swarm-1",
      seq: 2,
      channel: "ui",
      author: "shard-1",
      kind: "done",
      body: "@coordinator [done] Implemented UI and verified typecheck",
      mentions: ["coordinator"],
      screenshots: [{ path: "/tmp/swarm-preview.png", caption: "Swarm light theme" }],
      createdAt: 2000,
    },
    {
      swarmId: "swarm-1",
      seq: 3,
      channel: "main",
      author: "system",
      kind: "model_switch",
      body: "@verifier switched model to gemini-2.5-pro",
      mentions: ["verifier"],
      screenshots: [],
      createdAt: 3000,
    },
  ],
  screenshots: [
    {
      path: "/tmp/swarm-preview.png",
      caption: "Swarm light theme",
      author: "shard-1",
      seq: 2,
      createdAt: 2000,
    },
  ],
};

describe("Swarm Desktop UI", () => {
  it("renders SwarmRoster with pinned coordinator, grouped workers, selective worktree badges, and compact header option", () => {
    const html = renderToStaticMarkup(
      <SwarmRoster
        members={sampleMembers}
        selectedMemberName="shard-1"
        snapshot={baseSnapshot}
        onSelectMember={() => {}}
        onSwitchModel={async () => {}}
        onKillMember={async () => {}}
        onAddWorker={() => {}}
      />,
    );
    expect(html).toContain('data-testid="swarm-roster-header"');
    expect(html).toContain("coordinator");
    expect(html).toContain("@shard");
    expect(html).toContain("shard-1");
    expect(html).toContain("verifier");
    expect(html).toContain("retired-worker");
    expect(html).toContain("claude-opus-4-6");
    expect(html).toContain("gpt-5.4");
    expect(html).toContain("独立工作树");
    expect(html).toContain("独立分支");
    expect(html).not.toContain("共享目录");
    expect(html).toContain("终止 shard-1");

    const compactHtml = renderToStaticMarkup(
      <SwarmRoster
        members={sampleMembers}
        compact
        snapshot={baseSnapshot}
        onSelectMember={() => {}}
        onSwitchModel={async () => {}}
        onKillMember={async () => {}}
        onAddWorker={() => {}}
      />,
    );
    expect(compactHtml).not.toContain('data-testid="swarm-roster-header"');
  });

  it("renders SwarmModelSwitchDialog and SwarmKillConfirmDialog with worktree safety", () => {
    vi.stubGlobal("window", { prospero: {} });

    const modelHtml = renderToStaticMarkup(
      <SwarmModelSwitchDialog
        open
        member={sampleMembers[1]!}
        snapshot={baseSnapshot}
        onOpenChange={() => {}}
        onConfirm={async () => {}}
      />,
    );
    expect(modelHtml).toContain("切换 @shard-1 的模型");
    expect(modelHtml).toContain("切换原因");

    const killWorktreeHtml = renderToStaticMarkup(
      <SwarmKillConfirmDialog
        open
        member={sampleMembers[1]!}
        onOpenChange={() => {}}
        onConfirm={async () => {}}
      />,
    );
    expect(killWorktreeHtml).toContain("确认永久终止 @shard-1？");
    expect(killWorktreeHtml).toContain("隔离工作树清理提醒");
    expect(killWorktreeHtml).toContain("/Users/demo/Prospero/.worktrees/shard-1");
    expect(killWorktreeHtml).toContain("强制清理 Worktree");

    const killInheritHtml = renderToStaticMarkup(
      <SwarmKillConfirmDialog
        open
        member={sampleMembers[0]!}
        onOpenChange={() => {}}
        onConfirm={async () => {}}
      />,
    );
    expect(killInheritHtml).not.toContain("隔离工作树清理提醒");
  });

  it("renders SwarmOverview with threads, tasks, done summaries, conditional screenshots, and bootstrapping note", () => {
    const html = renderToStaticMarkup(
      <SwarmOverview
        detail={sampleDetail}
        onSelectMember={() => {}}
        onSwitchToBoard={() => {}}
      />,
    );
    expect(html).toContain("Swarm Mode Workbench");
    expect(html).toContain("Desktop UI");
    expect(html).toContain("Implement SwarmModePane and subviews");
    expect(html).toContain("Swarm light theme");
    expect(html).toContain('data-testid="swarm-screenshots-section"');
    expect(html).not.toContain("SWARM 总览目标");

    const noShotsHtml = renderToStaticMarkup(
      <SwarmOverview
        detail={{
          ...sampleDetail,
          screenshots: [],
          posts: sampleDetail.posts.map((p) => ({ ...p, screenshots: [] })),
        }}
        onSelectMember={() => {}}
        onSwitchToBoard={() => {}}
      />,
    );
    expect(noShotsHtml).not.toContain('data-testid="swarm-screenshots-section"');

    const bootstrappingHtml = renderToStaticMarkup(
      <SwarmOverview
        detail={{
          ...sampleDetail,
          overview: { goalTitle: "", goalLine: "", tasks: {}, threads: [] },
        }}
        onSelectMember={() => {}}
        onSwitchToBoard={() => {}}
      />,
    );
    expect(bootstrappingHtml).toContain("Coordinator 正在拆解工作流");
  });

  it("renders SwarmBoard posts, conditional channel bar, mentions, and computes @mention autocomplete candidates", () => {
    const html = renderToStaticMarkup(
      <SwarmBoard
        detail={sampleDetail}
        selectedChannel="all"
        onSelectChannel={() => {}}
        onPostMessage={async () => {}}
        onCreateChannel={async () => {}}
        onSelectMember={() => {}}
      />,
    );
    expect(html).toContain('data-testid="swarm-channel-bar"');
    expect(html).toContain("#main");
    expect(html).toContain("#ui");
    expect(html).toContain("#1");
    expect(html).toContain("#2");
    expect(html).toContain("brief");
    expect(html).toContain("done");
    expect(html).toContain("swarm-mention-chip");
    expect(html).toContain("Swarm light theme");

    const singleChannelHtml = renderToStaticMarkup(
      <SwarmBoard
        detail={{
          ...sampleDetail,
          channels: sampleDetail.channels.filter((c) => c.name === "main"),
        }}
        selectedChannel="all"
        onSelectChannel={() => {}}
        onPostMessage={async () => {}}
        onCreateChannel={async () => {}}
        onSelectMember={() => {}}
      />,
    );
    expect(singleChannelHtml).not.toContain('data-testid="swarm-channel-bar"');

    expect(findActiveMentionQuery("hello @sh", 9)).toEqual({ start: 6, query: "sh" });
    expect(findActiveMentionQuery("post to @#u", 11)).toEqual({ start: 8, query: "#u" });
    expect(findActiveMentionQuery("email@domain.com", 16)).toBeNull();

    const memberCandidates = buildMentionCandidates(
      sampleMembers,
      sampleDetail.channels,
      "sh",
    );
    expect(memberCandidates.map((c) => c.label)).toEqual(["@shard-1"]);

    const allCandidates = buildMentionCandidates(sampleMembers, sampleDetail.channels, "");
    expect(allCandidates.some((c) => c.label === "@all")).toBe(true);
    expect(allCandidates.some((c) => c.label === "@coordinator")).toBe(true);
    expect(allCandidates.some((c) => c.label === "@#ui")).toBe(true);
    expect(allCandidates.some((c) => c.label === "@retired-worker")).toBe(false);
  });

  it("renders SwarmMemberInspector, NewSwarmDialog, AddWorkerDialog, and SwarmModePane empty state", () => {
    vi.stubGlobal("window", {
      prospero: {
        readTimeline: vi.fn(),
        readTimelineChanges: vi.fn(),
        lookupTimeline: vi.fn(),
        cancelSessionPage: vi.fn(),
      },
    });

    const inspectorHtml = renderToStaticMarkup(
      <SwarmMemberInspector
        member={sampleMembers[1]}
        snapshot={baseSnapshot}
        onClose={() => {}}
        onOpenFullSession={() => {}}
      />,
    );
    expect(inspectorHtml).toContain("@shard-1");
    expect(inspectorHtml).toContain("gpt-5.4");
    expect(inspectorHtml).toContain("shard-1");

    const newSwarmHtml = renderToStaticMarkup(
      <NewSwarmDialog
        open
        snapshot={baseSnapshot}
        initialWorkspace="/Users/demo/CustomRepo"
        onOpenChange={() => {}}
        onCreateSwarm={async () => {}}
      />,
    );
    expect(newSwarmHtml).toContain("新建 Swarm 协同编队");
    expect(newSwarmHtml).toContain("Coordinator 运行配置");
    expect(newSwarmHtml).toContain("Prospero");
    expect(newSwarmHtml).toContain("/Users/demo/CustomRepo");

    const addWorkerHtml = renderToStaticMarkup(
      <AddWorkerDialog
        open
        swarmId="swarm-1"
        members={sampleMembers}
        channels={sampleDetail.channels}
        snapshot={baseSnapshot}
        onOpenChange={() => {}}
        onAddWorker={async () => {}}
      />,
    );
    expect(addWorkerHtml).toContain("添加 Swarm Worker");
    expect(addWorkerHtml).toContain("inherit");
    expect(addWorkerHtml).toContain("share");
    expect(addWorkerHtml).toContain("branch");
    expect(addWorkerHtml).toContain("分片模式");

    const emptyPaneHtml = renderToStaticMarkup(
      <SwarmModePane
        swarmId={undefined}
        swarms={[]}
        snapshot={baseSnapshot}
        supported
        onSelectSwarm={() => {}}
        onOpenNewSwarm={() => {}}
        onSwarmsUpdated={() => {}}
      />,
    );
    expect(emptyPaneHtml).toContain("欢迎来到 Prospero Swarm 模式");
    expect(emptyPaneHtml).toContain("新建 Swarm");

    const activePaneHtml = renderToStaticMarkup(
      <SwarmModePane
        swarmId="swarm-1"
        swarms={[sampleSummary]}
        snapshot={baseSnapshot}
        supported
        onSelectSwarm={() => {}}
        onOpenNewSwarm={() => {}}
        onSwarmsUpdated={() => {}}
        onBackToSessions={() => {}}
      />,
    );
    expect(activePaneHtml).toContain("Desktop Swarm UI");
    expect(activePaneHtml).toContain('aria-label="返回会话"');
    expect(activePaneHtml).not.toContain("swarm-inspector-pane");

    const warningHtml = renderToStaticMarkup(
      <SwarmWarningBanner
        warning="Preserved dirty worktree at /tmp/wt-shard-1"
        onDismiss={() => {}}
      />,
    );
    expect(warningHtml).toContain("swarm-warning-banner");
    expect(warningHtml).toContain("Preserved dirty worktree at /tmp/wt-shard-1");
    expect(warningHtml).toContain("关闭提醒");
  });

  it("integrates Swarm inside workspace ShellMode with 2-tab switching, WorkspaceTabs integration, and 2-column CSS", () => {
    const root = resolve(import.meta.dirname, "../src/renderer/src");
    const appSource = readFileSync(resolve(root, "App.tsx"), "utf8");
    const botsCss = readFileSync(resolve(root, "bots/bots.css"), "utf8");

    expect(appSource).toContain('type ShellMode = "workspace" | "bots"');
    expect(appSource).not.toContain('onShellModeChange("swarm")');
    expect(appSource).not.toContain('shellMode === "swarm"');
    expect(appSource).toContain("hasSidebarSwarmSection");
    expect(appSource).toContain('data-testid="sidebar-swarms-group"');
    expect(appSource).toContain('workspace-project-swarm-row');
    expect(appSource).toContain('id="workspace-swarm-panel"');
    expect(appSource).toContain('className="workspace-swarm-host"');
    expect(appSource).toContain("active={localWorkspaceVisible && !activeSwarmId}");
    expect(appSource).toContain("<SwarmModePane");
    expect(appSource).toContain("onBackToSessions={() => setSelectedSwarmId(undefined)}");

    expect(botsCss).toContain("grid-template-columns: repeat(2, minmax(0, 1fr))");
    expect(botsCss).toContain("gap: 4px;");
    expect(botsCss).toContain('[data-collapsible="icon"] .shell-mode-switch');
    expect(botsCss).toContain('[data-collapsible="icon"] .shell-mode-switch-btn span');

    const tabsSnapshot: DesktopSnapshot = {
      ...baseSnapshot,
      daemon: {
        ...baseSnapshot.daemon,
        sessions: [
          {
            id: "sess-normal",
            agent: "codex",
            kind: "structured",
            title: "Normal Session",
            cwd: "/Users/demo/Prospero",
            status: "idle",
          },
        ],
      },
    };
    const tabsHtml = renderToStaticMarkup(
      <WorkspaceTabs
        snapshot={tabsSnapshot}
        openIds={["sess-normal"]}
        activeId="sess-normal"
        swarms={[sampleSummary]}
        activeSwarmId="swarm-1"
        onSelectSwarm={() => {}}
        onCloseSwarm={() => {}}
        onActivate={() => {}}
        onClose={() => {}}
        onTogglePin={() => {}}
        onReorder={() => {}}
        onNewSession={() => {}}
      />,
    );
    expect(tabsHtml).toContain("Normal Session");
    expect(tabsHtml).toContain("Desktop Swarm UI");
    expect(tabsHtml).toContain('data-testid="workspace-swarm-tab-swarm-1"');
    expect(tabsHtml).not.toContain('data-testid="workspace-tab-new-swarm"');
    expect(tabsHtml).toContain('class="workspace-tab workspace-swarm-tab is-active"');
    expect(tabsHtml).toContain('id="workspace-tab-sess-normal" role="tab" aria-controls="workspace-session-panel" aria-selected="false"');
  });

  it("exposes Swarm inside right ContextDock tools and renders SwarmDockPane", () => {
    expect(DOCK_TOOLS).toContain("swarm");

    const contextTabsHtml = renderToStaticMarkup(
      <ContextTabs
        state={{ tabs: ["files", "swarm"], active: "swarm", visible: true }}
        onChange={() => {}}
        onHide={() => {}}
        documents={undefined}
      />,
    );
    expect(contextTabsHtml).toContain("Swarm");
    expect(contextTabsHtml).toContain('id="dock-tab-swarm"');
    expect(contextTabsHtml).toContain('aria-controls="dock-panel-swarm"');

    const dockUnavailableHtml = renderToStaticMarkup(
      <SwarmDockPane
        session={undefined}
        root="/Users/demo/Prospero"
        snapshot={{
          ...baseSnapshot,
          daemon: { ...baseSnapshot.daemon, running: false },
        }}
        active
      />,
    );
    expect(dockUnavailableHtml).toContain('data-testid="swarm-dock-pane"');
    expect(dockUnavailableHtml).toContain("Swarm 暂不可用");

    vi.stubGlobal("window", {
      prospero: {
        swarmAction: vi.fn(async () => ({ ok: true, swarms: [] })),
        onSwarmsChanged: vi.fn(() => () => {}),
      },
    });
    const dockSource = readFileSync(
      resolve(import.meta.dirname, "../src/renderer/src/swarm/SwarmDockPane.tsx"),
      "utf8",
    );
    expect(dockSource).toContain('data-testid="swarm-dock-bar"');
    expect(dockSource).toContain('data-testid="swarm-dock-empty"');
    expect(dockSource).toContain("swarms.length > 1");
    expect(dockSource).not.toContain("swarm-dock-header");
    expect(dockSource).not.toContain("swarm-dock-tabs");

    const dockEmptyHtml = renderToStaticMarkup(
      <SwarmDockPane
        session={undefined}
        root="/Users/demo/Prospero"
        snapshot={baseSnapshot}
        active
        onOpenNewSwarm={() => {}}
      />,
    );
    expect(dockEmptyHtml).toContain('data-testid="swarm-dock-pane"');
  });

  it("renders AGY wake badges, Stall check button, NewSwarmDialog mode switch, and SwarmBlackboard DAG", () => {
    const rosterHtml = renderToStaticMarkup(
      <SwarmRoster
        members={sampleMembers}
        snapshot={baseSnapshot}
        onSelectMember={() => {}}
        onSwitchModel={async () => {}}
        onKillMember={async () => {}}
        onAddWorker={() => {}}
      />,
    );
    expect(rosterHtml).toContain('data-testid="swarm-wake-shard-1"');
    expect(rosterHtml).toContain("#2");

    vi.stubGlobal("window", {
      prospero: {
        swarmAction: vi.fn(async () => ({ ok: true, swarm: sampleDetail })),
        onSwarmsChanged: vi.fn(() => () => {}),
      },
    });

    const modeDialogHtml = renderToStaticMarkup(
      <NewSwarmDialog
        open
        snapshot={baseSnapshot}
        onOpenChange={() => {}}
        onCreateSwarm={async () => {}}
      />,
    );
    expect(modeDialogHtml).toContain('data-testid="swarm-mode-collaborative"');
    expect(modeDialogHtml).toContain('data-testid="swarm-mode-blackboard"');

    const collabPaneHtml = renderToStaticMarkup(
      <SwarmModePane
        swarmId="swarm-1"
        swarms={[sampleSummary]}
        snapshot={baseSnapshot}
        supported
        onSelectSwarm={() => {}}
        onOpenNewSwarm={() => {}}
        onSwarmsUpdated={() => {}}
      />,
    );
    expect(collabPaneHtml).toContain('data-testid="swarm-check-stall-btn"');

    const bbDetail: SwarmDetail = {
      ...sampleDetail,
      swarm: {
        ...sampleSummary,
        id: "swarm-bb",
        mode: "blackboard",
        coordinatorSessionId: "blackboard",
        memberCount: 0,
        factCount: 2,
        openIntentCount: 1,
        runningIntentCount: 1,
        hintCount: 1,
      },
      members: [],
      blackboard: {
        origin: "Repo baseline",
        goal: "Audit Swarm architecture",
        config: {
          bootstrapEnabled: true,
          maxIntentsPerReason: 4,
          maxConcurrency: 3,
          paused: false,
          exploreAgent: "codex",
          exploreModel: "gpt-5.4",
        },
        facts: [
          { swarmId: "swarm-bb", id: "f001", description: "Repo baseline", creator: "user", createdAt: 1 },
          { swarmId: "swarm-bb", id: "f002", description: "Found SQLite v38", creator: "bootstrap", createdAt: 2 },
        ],
        intents: [
          {
            swarmId: "swarm-bb",
            id: "i001",
            from: ["f001"],
            toFactId: "f002",
            description: "Inspect schema",
            kind: "bootstrap",
            status: "concluded",
            creator: "bootstrap",
            createdAt: 1,
          },
          {
            swarmId: "swarm-bb",
            id: "i002",
            from: ["f002"],
            description: "Check monitor stalls",
            kind: "explore",
            status: "running",
            creator: "reason",
            workerName: "explore-i002",
            sessionId: "sess-exp",
            createdAt: 3,
          },
        ],
        hints: [
          { swarmId: "swarm-bb", id: "h001", content: "Prioritize tests", creator: "user", createdAt: 1 },
        ],
        reasons: [],
      },
    };

    const bbHtml = renderToStaticMarkup(
      <SwarmBlackboard detail={bbDetail} onAction={async () => {}} onOpenSession={() => {}} />,
    );
    expect(bbHtml).toContain('data-testid="swarm-blackboard"');
    expect(bbHtml).toContain('data-testid="bb-graph-view"');
    expect(bbHtml).toContain('data-testid="bb-node-f001"');
    expect(bbHtml).toContain('data-testid="bb-node-i002"');
    expect(bbHtml).toContain('data-testid="bb-hint-input"');
    expect(bbHtml).toContain("Check monitor stalls");

    const bbCompactHtml = renderToStaticMarkup(
      <SwarmBlackboard detail={bbDetail} compact onAction={async () => {}} />,
    );
    expect(bbCompactHtml).toContain('data-testid="bb-list-view"');
    expect(bbCompactHtml).toContain('data-testid="bb-hint-h001"');
  });
});
