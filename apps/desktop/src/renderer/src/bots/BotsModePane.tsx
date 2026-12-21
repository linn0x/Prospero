import { useEffect, useMemo, useRef, useState } from "react";
import {
  BellRing,
  Bot,
  Brain,
  Clock,
  MessageSquarePlus,
  PanelRight,
  ArrowLeft,
  ChevronRight,
  RotateCcw,
  Send,
  Settings,
  Sparkles,
} from "lucide-react";
import type {
  BotThread,
  DesktopSnapshot,
  PublicBot,
  SessionInfo,
} from "../../../shared/types";
import { taskLabel, reminderTitle, formatNextRunRelative } from "./bot-helpers";
import { Button } from "@/components/ui/button";
import { InputGroup, InputGroupTextarea } from "@/components/ui/input-group";
import { Spinner } from "@/components/ui/spinner";
import { ChatPane } from "../ChatPane";
import { useLocale } from "../locale";
import { displayError } from "../state";
import { BotCapabilitiesPanel } from "./BotCapabilitiesPanel";
import { ReminderSidebar } from "./ReminderSidebar";
import { BotConversationList } from "./BotConversationList";
import type { BotEditorSection } from "./BotEditorDialog";
import { BotInspectorSheet, type BotStudioTab } from "./BotInspectorSheet";
import { BotMemoryPanel } from "./BotMemoryPanel";
import { BotTasksPanel } from "./BotTasksPanel";
import { runBotAction } from "./use-bots";

export type BotWorkbenchTab = "chat" | "tasks" | "memory" | "capabilities";

const MASTER_STARTERS_ZH = [
  "帮我梳理今天的核心事项与优先级",
  "结合我的长期记忆，整理一份近期重点简报",
  "帮我设置一个每天早上 8 点的工作日报任务",
];

const MASTER_STARTERS_EN = [
  "Help me plan today's priorities",
  "Summarize key context from my long-term memory",
  "Set up a daily 8:00 AM briefing task",
];

const SUB_STARTERS_ZH = [
  "介绍一下你的职责与可用能力",
  "读取并整理你当前的长期记忆",
  "帮我制定今天的工作计划",
];

const SUB_STARTERS_EN = [
  "Introduce your role and capabilities",
  "Review your long-term memory notes",
  "Draft an action plan for today",
];

export function BotsModePane({
  bot,
  activeThread,
  snapshot,
  onSelectThread,
  onArchiveThread,
  onEditBot,
  onOpenNewBot,
  onBotsUpdated,
}: {
  bot: PublicBot | undefined;
  activeThread: BotThread | undefined;
  snapshot: DesktopSnapshot;
  onSelectThread: (botId: string, threadId: string) => void;
  onArchiveThread: (botId: string, threadId: string) => void;
  onEditBot: (bot: PublicBot, section?: BotEditorSection) => void;
  onOpenNewBot: () => void;
  onBotsUpdated: (bots: PublicBot[]) => void;
}) {
  const { language, t } = useLocale();
  const [workbenchTab, setWorkbenchTab] = useState<BotWorkbenchTab>("chat");
  const [inspectorOpen, setInspectorOpen] = useState(false);
  const [inspectorTab, setInspectorTab] = useState<BotStudioTab>("memory");
  const paneRef = useRef<HTMLDivElement>(null);
  const [compact, setCompact] = useState(false);
  const [desktopListOpen, setDesktopListOpen] = useState(true);
  const [compactListOpen, setCompactListOpen] = useState(false);
  const listOpen = compact ? compactListOpen : desktopListOpen;
  const setListOpen = compact ? setCompactListOpen : setDesktopListOpen;
  useEffect(() => {
    const pane = paneRef.current;
    if (!pane) return;
    const observer = new ResizeObserver(([entry]) => {
      if (entry) setCompact(entry.contentRect.width <= 700);
    });
    observer.observe(pane);
    return () => observer.disconnect();
  }, [bot?.id]);
  const [focusedTask, setFocusedTask] = useState<string>();
  const openTasks = (taskId?: string) => {
    setFocusedTask(taskId);
    setCompactListOpen(false);
    setWorkbenchTab("tasks");
  };
  const [creatingThread, setCreatingThread] = useState(false);
  const [heroPrompt, setHeroPrompt] = useState("");
  const [heroError, setHeroError] = useState<string | undefined>(undefined);
  const [hydratedSession, setHydratedSession] = useState<SessionInfo | undefined>(undefined);
  const [memoryBannerBusy, setMemoryBannerBusy] = useState(false);
  const [noticeBusy, setNoticeBusy] = useState(false);
  const [nowMs, setNowMs] = useState(() => Date.now());
  const ensuredPrimaryForRef = useRef<Set<string>>(new Set());

  useEffect(() => {
    setWorkbenchTab("chat");
  }, [bot?.id]);

  useEffect(() => {
    if (bot?.id && bot.threads.length > 0) {
      ensuredPrimaryForRef.current.delete(bot.id);
    }
  }, [bot?.id, bot?.threads.length]);

  useEffect(() => {
    const timer = window.setInterval(() => setNowMs(Date.now()), 60_000);
    return () => window.clearInterval(timer);
  }, []);

  // Auto-enter persistent Primary Thread when opening a Bot with no active thread
  useEffect(() => {
    if (!bot || activeThread) return;
    if (ensuredPrimaryForRef.current.has(bot.id)) return;
    ensuredPrimaryForRef.current.add(bot.id);
    let cancelled = false;
    let settled = false;
    void runBotAction({ kind: "thread.ensure_primary", botId: bot.id })
      .then((res) => {
        settled = true;
        if (cancelled) return;
        if (res.bots) onBotsUpdated(res.bots);
        if (res.thread) onSelectThread(bot.id, res.thread.id);
      })
      .catch(() => {
        settled = true;
        ensuredPrimaryForRef.current.delete(bot.id);
      });
    return () => {
      cancelled = true;
      if (!settled) {
        ensuredPrimaryForRef.current.delete(bot.id);
      }
    };
  }, [activeThread, bot, onBotsUpdated, onSelectThread]);

  // Clear unread proactive badge when opening an unread thread
  useEffect(() => {
    if (workbenchTab !== "chat" || !bot || !activeThread || activeThread.unreadCount <= 0) return;
    void runBotAction({
      kind: "thread.mark_read",
      botId: bot.id,
      threadId: activeThread.id,
    })
      .then((res) => {
        if (res.bots) onBotsUpdated(res.bots);
      })
      .catch(() => undefined);
  }, [activeThread?.id, activeThread?.unreadCount, bot?.id, onBotsUpdated, workbenchTab]);

  const liveSession = useMemo(() => {
    if (!activeThread) return undefined;
    return snapshot.daemon.sessions.find((item) => item.id === activeThread.sessionId);
  }, [activeThread, snapshot.daemon.sessions]);

  useEffect(() => {
    if (!activeThread || liveSession) {
      setHydratedSession(undefined);
      return;
    }
    if (typeof window.prospero?.listSessions !== "function") return;
    let cancelled = false;
    void window.prospero
      .listSessions({ ids: [activeThread.sessionId], limit: 1 })
      .then((page) => {
        if (cancelled) return;
        const found = page.items.find((item) => item.id === activeThread.sessionId);
        if (found) setHydratedSession(found);
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [activeThread, liveSession]);

  const resolvedSession = useMemo<SessionInfo | undefined>(() => {
    if (!activeThread) return undefined;
    if (liveSession) return liveSession;
    if (hydratedSession?.id === activeThread.sessionId) return hydratedSession;
    if (!bot) return undefined;
    return {
      id: activeThread.sessionId,
      agent: bot.agent,
      kind: "structured",
      historyMode: "paged" as const,
      title: activeThread.title,
      cwd: bot.workspace,
      status: "idle",
      ...(bot.accountId ? { accountId: bot.accountId } : {}),
      ...(bot.model ? { model: bot.model } : {}),
      ...(bot.effort ? { effort: bot.effort } : {}),
    };
  }, [activeThread, bot, hydratedSession, liveSession]);

  const resolvedAccount = useMemo(() => {
    const id = resolvedSession?.accountId ?? bot?.accountId;
    if (!id) return undefined;
    return snapshot.accounts.find((item) => item["id"] === id);
  }, [bot?.accountId, resolvedSession?.accountId, snapshot.accounts]);

  const speakerNames = useMemo(() => {
    const map: Record<string, string> = {};
    for (const sender of bot?.feishuStatus.recentSenders ?? []) {
      const name = sender.name?.trim();
      if (sender.openId && name) map[sender.openId] = name;
    }
    for (const admin of bot?.feishu.adminUsers ?? []) {
      const name = admin.name?.trim();
      if (admin.openId && name) map[admin.openId] = name;
    }
    return map;
  }, [bot?.feishu.adminUsers, bot?.feishuStatus.recentSenders]);

  const recentAddedMemory = useMemo(() => {
    const ev = bot?.recentMemoryEvents?.[0];
    if (!ev || ev.reverted || ev.action !== "added") return undefined;
    if (nowMs - ev.createdAt > 10 * 60_000) return undefined;
    return ev;
  }, [bot?.recentMemoryEvents, nowMs]);

  if (!bot) {
    return (
      <div className="bots-pane">
        <div className="bots-hero">
          <div className="bots-hero-avatar">
            <Bot className="size-8 text-primary" />
          </div>
          <h2 className="text-lg font-semibold">
            {t("欢迎来到 Prospero Bot 模式", "Welcome to Prospero Bot Mode")}
          </h2>
          <p className="text-sm text-muted-foreground">
            {t(
              "正在连接本地 Daemon 加载你的个人智能体与子 Bot 团队…",
              "Connecting to local daemon to load your Personal Agent and Sub-Bots…",
            )}
          </p>
          <Button onClick={onOpenNewBot}>
            <Sparkles data-icon="inline-start" />
            {t("新建子 Bot", "Create Sub-Bot")}
          </Button>
        </div>
      </div>
    );
  }

  const startNewThread = async (initialPrompt?: string): Promise<void> => {
    if (creatingThread) return;
    setCreatingThread(true);
    setHeroError(undefined);
    try {
      const prompt = initialPrompt?.trim();
      const background = bot.kind === "master" && Boolean(window.prospero?.botWork);
      const result = prompt && !background
        ? await runBotAction({
            kind: "thread.dispatch",
            botId: bot.id,
            task: prompt,
            threadId: null,
            title: null,
          })
        : await runBotAction({
            kind: "thread.create",
            botId: bot.id,
            title: null,
          });
      if (result.bots) onBotsUpdated(result.bots);
      if (result.thread) {
        if (prompt && background) await window.prospero.botWork(result.thread.sessionId, { kind: "submit", prompt, anchor: "" });
        setCompactListOpen(false);
        onSelectThread(bot.id, result.thread.id);
      }
      setHeroPrompt("");
    } catch (reason) {
      setHeroError(displayError(reason));
    } finally {
      setCreatingThread(false);
    }
  };

  const ackLatestNotice = async (): Promise<void> => {
    if (noticeBusy) return;
    setNoticeBusy(true);
    try {
      const res = await runBotAction({
        kind: "notices.ack",
        botId: bot.id,
        noticeId: bot.latestProactiveNotice?.id ?? null,
      });
      if (res.bots) onBotsUpdated(res.bots);
    } finally {
      setNoticeBusy(false);
    }
  };

  const undoRecentMemory = async (): Promise<void> => {
    if (!recentAddedMemory || memoryBannerBusy) return;
    setMemoryBannerBusy(true);
    try {
      const res = await runBotAction({
        kind: "memory.item.delete",
        botId: bot.id,
        itemId: recentAddedMemory.itemId,
      });
      if (res.bots) onBotsUpdated(res.bots);
    } finally {
      setMemoryBannerBusy(false);
    }
  };

  const noticeThread = bot.threads.find(thread => thread.id === bot.latestProactiveNotice?.threadId);
  const scheduled = bot.tasks.filter(item => item.status === "enabled")
    .sort((a, b) => (a.nextRunAt ?? Infinity) - (b.nextRunAt ?? Infinity));
  const activeTaskCount = scheduled.length;
  const activeMemoryCount = bot.memoryItems.filter((item) => !item.archived).length;
  const starters =
    bot.kind === "master"
      ? language === "zh"
        ? MASTER_STARTERS_ZH
        : MASTER_STARTERS_EN
      : language === "zh"
        ? SUB_STARTERS_ZH
        : SUB_STARTERS_EN;

  const displayTitle = activeThread?.isPrimary
    ? undefined
    : activeThread?.chatName || (activeThread?.channel === "desktop" && reminderTitle(activeThread.title)) || activeThread?.title;
  const identity = (
    <div className="bots-pane-identity" title={[bot.agent, bot.model].filter(Boolean).join(" · ")}>
      <span className="bots-pane-avatar" aria-hidden="true">{bot.avatar}</span>
      <h2 className="truncate">{bot.name}</h2>
      {displayTitle && workbenchTab === "chat" && (
        <span className="bot-thread-crumb truncate" title={displayTitle}>{displayTitle}</span>
      )}
    </div>
  );
  const actions = (
    <div className="bots-pane-actions">
      {workbenchTab === "chat" && !listOpen && (
        <Button variant="ghost" size="icon-sm" aria-label={t("新对话", "New chat")} title={t("新对话", "New chat")}
          disabled={creatingThread} onClick={() => void startNewThread()}>
          {creatingThread ? <Spinner /> : <MessageSquarePlus />}
        </Button>
      )}
      <Button variant="ghost" size="icon-sm" aria-label={t("配置", "Settings")} title={t("配置", "Settings")} onClick={() => onEditBot(bot)}>
        <Settings />
      </Button>
      {workbenchTab === "chat" && (
        <Button variant="ghost" size="icon-sm" aria-expanded={listOpen}
          aria-label={t("对话与任务侧栏", "Chats and tasks sidebar")}
          title={t("对话与任务侧栏", "Chats and tasks sidebar")}
          onClick={() => setListOpen(prev => !prev)}>
          <PanelRight />
        </Button>
      )}
    </div>
  );
  const sideTools = (
    <nav className="bot-side-tools" aria-label={t("助手工具", "Assistant tools")}>
      <Button variant="ghost" size="sm" onClick={() => setWorkbenchTab("memory")}>
        <Brain />{t("记忆", "Memory")}{activeMemoryCount > 0 && <small>{activeMemoryCount}</small>}
      </Button>
      <Button variant="ghost" size="sm" onClick={() => setWorkbenchTab("capabilities")}>
        <Sparkles />{t("能力", "Skills")}
      </Button>
    </nav>
  );
  const routines = (
    <section className="bot-routines">
      <button type="button" data-slot="bot-control" className="bot-routine-heading" onClick={() => openTasks()}>
        <Clock className="size-4" />{t("定时任务", "Routines")}
        {activeTaskCount > 0 && <small>{activeTaskCount}</small>}
        <ChevronRight className="ml-auto size-4" />
      </button>
      {scheduled.slice(0, 3).map(task => (
        <button type="button" data-slot="bot-control" className="bot-routine" key={task.id}
          onClick={() => openTasks(task.id)}>
          <span className="truncate">{taskLabel(task.name)}</span>
          <small>{formatNextRunRelative(task.nextRunAt, t)}</small>
        </button>
      ))}
    </section>
  );

  const conversations = (
    <BotConversationList
      beforeList={routines}
      afterList={sideTools}
      botId={bot.id}
      threads={bot.threads}
      sessions={snapshot.daemon.sessions}
      adminUsers={bot.feishu.adminUsers}
      feishuEnabled={bot.feishu.enabled}
      activeThreadId={activeThread?.id}
      creatingThread={creatingThread}
      onSelectThread={(botId, id) => {
        setCompactListOpen(false);
        onSelectThread(botId, id);
      }}
      onNewThread={() => void startNewThread()}
      onArchiveThread={onArchiveThread}
    />
  );

  return (
    <div ref={paneRef} className="bots-pane" data-testid="bots-mode-pane">
      {(workbenchTab !== "chat" || !resolvedSession) && (
        <header className="bots-pane-header">
          {workbenchTab !== "chat" && (
            <Button variant="ghost" size="sm" onClick={() => setWorkbenchTab("chat")}>
              <ArrowLeft />{t("对话", "Chat")}
            </Button>
          )}
          {identity}
          {actions}
        </header>
      )}
      {workbenchTab === "tasks" ? (
        <BotTasksPanel focusedTask={focusedTask} bot={bot} onBotsUpdated={onBotsUpdated} />
      ) : workbenchTab === "memory" ? (
        <BotMemoryPanel
          bot={bot}
          activeThread={activeThread}
          onBotsUpdated={onBotsUpdated}
          onOpenMarkdownInspector={() => {
            setInspectorTab("memory");
            setInspectorOpen(true);
          }}
        />
      ) : workbenchTab === "capabilities" ? (
        <BotCapabilitiesPanel
          bot={bot}
          onBotsUpdated={onBotsUpdated}
          onEditPersona={() => onEditBot(bot, "persona")}
          onEditFeishu={() => onEditBot(bot, "feishu")}
          onOpenFeishuAccess={() => {
            setInspectorTab("access");
            setInspectorOpen(true);
          }}
        />
      ) : (
        <div className="bots-pane-split">
          {listOpen && (
            bot.kind === "master" && bot.tasks.some(task => /^工作提醒 · [a-f0-9]{12}$/.test(task.name))
              ? <ReminderSidebar key={bot.id} bot={bot} onView={threadId => {
                  setCompactListOpen(false);
                  onSelectThread(bot.id,threadId);
                }}>{conversations}</ReminderSidebar>
              : conversations
          )}

          <div className="bots-pane-body">
            {/* Proactive Reminder & Active Memory Banners */}
            {(bot.unreadProactiveCount > 0 && bot.latestProactiveNotice) && (
              <div className="bot-proactive-banner" role="status">
                <div className="flex items-center gap-2 min-w-0">
                  <BellRing className="size-4 text-primary shrink-0" />
                  <div className="min-w-0 truncate text-xs">
                    <strong>{taskLabel(bot.latestProactiveNotice.title)}</strong>
                    <span className="text-muted-foreground"> — {bot.latestProactiveNotice.summary}</span>
                  </div>
                </div>
                <div className="flex items-center gap-1.5 shrink-0">
                  {noticeThread && noticeThread.id !== activeThread?.id ? (
                    <Button variant="outline" size="xs" onClick={() => {
                      setCompactListOpen(false);
                      onSelectThread(bot.id, noticeThread.id);
                    }}>
                      {t("查看提醒", "View reminder")}
                    </Button>
                  ) : (
                    <Button variant="outline" size="xs" onClick={() => openTasks()}>
                      {t("查看任务", "View Tasks")}
                    </Button>
                  )}
                  <Button size="xs" disabled={noticeBusy} onClick={() => void ackLatestNotice()}>
                    {t("知道了", "Got it")}
                  </Button>
                </div>
              </div>
            )}

            {recentAddedMemory && (
              <div className="bot-memory-toast-pill" role="status">
                <div className="flex items-center gap-1.5 min-w-0 text-xs">
                  <Brain className="size-3.5 text-primary shrink-0" />
                  <span className="font-medium shrink-0">{t("已记住：", "Remembered:")}</span>
                  <span className="truncate text-muted-foreground">{recentAddedMemory.summary}</span>
                </div>
                <div className="flex items-center gap-1 shrink-0">
                  <Button variant="ghost" size="xs" onClick={() => setWorkbenchTab("memory")}>
                    {t("查看", "View")}
                  </Button>
                  <Button
                    variant="ghost"
                    size="xs"
                    disabled={memoryBannerBusy}
                    onClick={() => void undoRecentMemory()}
                  >
                    <RotateCcw className="size-3" />
                    {t("撤销", "Undo")}
                  </Button>
                </div>
              </div>
            )}

            {resolvedSession ? (
              <ChatPane
                key={resolvedSession.id}
                session={resolvedSession}
                account={resolvedAccount}
                snapshot={snapshot}
                botContext={{
                  parallel: bot.kind === "master" && activeThread?.channel === "desktop",
                  name: bot.name,
                  avatar: bot.avatar,
                  description: bot.description,
                  threadTitle: activeThread?.title,
                  headerIdentity: identity,
                  headerActions: actions,
                  channel: activeThread?.channel,
                  speakerNames,
                }}
                onMissingSession={() => {
                  if (activeThread) onArchiveThread(bot.id, activeThread.id);
                }}
              />
            ) : (
              <div className="bots-hero">
                <div className="bots-hero-avatar-wrap">
                  <div className="bots-hero-avatar">{bot.avatar}</div>
                </div>
                <div className="grid gap-1.5">
                  <h3 className="text-lg font-semibold tracking-tight">{bot.name}</h3>
                  <p className="text-sm text-muted-foreground max-w-md mx-auto">
                    {bot.description ||
                      t(
                        "永续个人智能体：默认开启主对话流，记住你的偏好并支持后台定时巡检与主动提醒。",
                        "Always-on personal agent with persistent memory, background tasks, and proactive alerts.",
                      )}
                  </p>
                </div>

                {heroError && (
                  <p className="text-xs text-destructive" role="alert">
                    {heroError}
                  </p>
                )}

                <div className="w-full max-w-xl grid gap-2.5">
                  <InputGroup className="h-auto rounded-2xl border-border/90 bg-card shadow-sm transition-shadow focus-within:border-ring focus-within:shadow-md">
                    <InputGroupTextarea
                      rows={3}
                      value={heroPrompt}
                      disabled={creatingThread}
                      placeholder={t(
                        `向 ${bot.name} 发送一条消息…`,
                        `Message ${bot.name}…`,
                      )}
                      onChange={(event) => setHeroPrompt(event.target.value)}
                      onKeyDown={(event) => {
                        if (event.key === "Enter" && !event.shiftKey && !event.nativeEvent.isComposing) {
                          event.preventDefault();
                          if (heroPrompt.trim()) void startNewThread(heroPrompt);
                        }
                      }}
                    />
                  </InputGroup>
                  <div className="flex flex-wrap items-center justify-between gap-2 px-0.5">
                    <span className="text-xs text-muted-foreground">
                      {t(
                        "支持自由切换模型源、后台定时提醒与长期记忆沉淀",
                        "Supports model switching, background reminders, and persistent memory",
                      )}
                    </span>
                    <Button
                      disabled={creatingThread || !heroPrompt.trim()}
                      onClick={() => void startNewThread(heroPrompt)}
                    >
                      {creatingThread ? <Spinner data-icon="inline-start" /> : <Send data-icon="inline-start" />}
                      {t("开始对话", "Start chat")}
                    </Button>
                  </div>
                </div>

                <div className="bots-hero-prompts">
                  {starters.map((prompt) => (
                    <button
                      key={prompt}
                      type="button"
                      data-slot="bot-control"
                      className="bots-hero-prompt-card"
                      disabled={creatingThread}
                      onClick={() => void startNewThread(prompt)}
                    >
                      <Sparkles className="size-3.5 shrink-0 text-primary" aria-hidden="true" />
                      <span className="text-left leading-snug">{prompt}</span>
                    </button>
                  ))}
                </div>
              </div>
            )}
          </div>
        </div>
      )}

      <BotInspectorSheet
        open={inspectorOpen}
        bot={bot}
        activeThread={activeThread}
        initialTab={inspectorTab}
        onOpenChange={setInspectorOpen}
        onBotsUpdated={onBotsUpdated}
        onEditBot={(targetSection) => {
          setInspectorOpen(false);
          onEditBot(bot, targetSection ?? "persona");
        }}
      />
    </div>
  );
}
