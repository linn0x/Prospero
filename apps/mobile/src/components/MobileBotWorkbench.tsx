import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  BackHandler,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  Text,
  View,
} from "react-native";
import { Stack, useFocusEffect } from "expo-router";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { Attachment, BotTask, ModelSource, PublicBot, S2CMessage } from "@prospero/protocol";
import { ChatView } from "@/components/ChatView";
import { Icon } from "@/components/Icon";
import { Sheet, SheetAction } from "@/components/Sheet";
import { toast } from "@/components/Toast";
import { draftKeyFor, editDraft, EMPTY_DRAFT, type Draft } from "@/lib/assistant-draft";
import { pickFromLibrary, type PickedImage } from "@/lib/attach";
import {
  mobileBotHarnessLabel,
  mobileBotWorkingStatus,
  type MobileBotSourceOption,
  mobileMemoryCategoryLabel,
  sortMobileBotThreads,
  splitMobileMemoryItems,
} from "@/lib/bot-helpers";
import { deliveryFailureText } from "@/lib/outbound-queue";
import { useMobileTheme } from "@/lib/theme";
import { useMobileBots } from "@/lib/use-bots";
import { useHostConnection } from "@/lib/use-host-connection";
import { BotComposerBar } from "./bots/BotComposerBar";
import { BotEditorSheet, type BotEditorSheetRoute } from "./bots/BotEditorSheet";
import { BotListPage } from "./bots/BotListPage";
import { BotMemorySheet, type MemorySheetRoute } from "./bots/BotMemorySheet";
import { BotTasksSheet, type TaskSheetRoute } from "./bots/BotTasksSheet";
import { BotThreadsSheet } from "./bots/BotThreadsSheet";
import { BotProfilePage } from "./bots/BotProfilePage";
import { useBotWorkbenchStyles } from "./bots/styles";

type RuntimeAgentModel = Extract<S2CMessage, { type: "agent.models" }>["models"][number];

type BotSheetState =
  | { kind: "menu" }
  | { kind: "threads" }
  | TaskSheetRoute
  | MemorySheetRoute
  | BotEditorSheetRoute
  | null;

/** 助理模式的页面：首页是 Bot 列表，点进去是对话，任务与记忆从资料页进入。 */
type BotTab = "list" | "chat" | "profile" | "tasks" | "memory";

/** 新对话里输入框上方的快捷短语，点一下填进输入框。 */
const QUICK_PHRASES = ["梳理今天的安排", "总结最近的会议"];

export function MobileBotWorkbench({
  hostId,
  embedded = false,
  onBotUnreadChange,
  onDetailChange,
}: {
  hostId: string | undefined;
  embedded?: boolean;
  onDetailChange?: (detail: boolean) => void;
  onBotUnreadChange?: (count: number) => void;
}) {
  const { host, conn, runtime } = useHostConnection(hostId);
  const { palette } = useMobileTheme();
  const styles = useBotWorkbenchStyles();
  const insets = useSafeAreaInsets();
  const {
    supported: botsSupported,
    bots,
    loading,
    error,
    refresh,
    runAction,
  } = useMobileBots(conn, runtime.status, runtime.hostInfo?.capabilities);

  const [selectedBotId, setSelectedBotId] = useState<string>("master");
  const [selectedThreadsByBot, setSelectedThreadsByBot] = useState<Record<string, string>>({});
  const [activeSheet, setActiveSheet] = useState<BotSheetState>(null);
  // 任务与记忆是资料页下的独立页面，各自维护页内的列表 / 详情 / 编辑路由。
  const [tabState, setTabState] = useState<BotTab>("list");
  const [tasksRoute, setTasksRoute] = useState<TaskSheetRoute>({ kind: "tasks" });
  const [memoryRoute, setMemoryRoute] = useState<MemorySheetRoute>({ kind: "memory" });
  const tab: BotTab = embedded ? tabState : "chat";

  const [drafts, setDrafts] = useState<Record<string, Draft>>({});
  const [sending, setSending] = useState(false);
  const [bannerBusy, setBannerBusy] = useState(false);

  const [modelLoading, setModelLoading] = useState(false);
  const [modelOptions, setModelOptions] = useState<RuntimeAgentModel[]>([]);
  const [activeModelId, setActiveModelId] = useState<string | undefined>(undefined);
  const [activeEffort, setActiveEffort] = useState<string | undefined>(undefined);

  const ensuredPrimaryRef = useRef<Set<string>>(new Set());

  // Reset per-host workbench state whenever active host changes.
  const [prevHostId, setPrevHostId] = useState(hostId);
  if (prevHostId !== hostId) {
    setPrevHostId(hostId);
    setSelectedBotId("master");
    setSelectedThreadsByBot({});
    setActiveSheet(null);
    setTabState("list");
    setTasksRoute({ kind: "tasks" });
    setMemoryRoute({ kind: "memory" });
    setDrafts({});
    setActiveModelId(undefined);
    setActiveEffort(undefined);
    setModelOptions([]);
  }
  useEffect(() => {
    ensuredPrimaryRef.current.clear();
  }, [hostId]);

  const totalBotUnread = useMemo(
    () => bots.reduce((sum, b) => sum + (b.unreadProactiveCount ?? 0), 0),
    [bots],
  );

  useEffect(() => {
    onBotUnreadChange?.(totalBotUnread);
  }, [onBotUnreadChange, totalBotUnread]);

  const activeBot = useMemo<PublicBot | undefined>(
    () => bots.find((b) => b.id === selectedBotId) ?? bots.find((b) => b.id === "master") ?? bots[0],
    [bots, selectedBotId],
  );

  const activeThread = useMemo(() => {
    if (!activeBot) return undefined;
    const chosenId = selectedThreadsByBot[activeBot.id];
    const sorted = sortMobileBotThreads(activeBot.threads);
    return (
      (chosenId ? sorted.find((t) => t.id === chosenId) : undefined) ??
      sorted.find((t) => t.isPrimary) ??
      (embedded ? undefined : sorted[0])
    );
  }, [activeBot, embedded, selectedThreadsByBot]);

  const draftKey = draftKeyFor(hostId, activeBot?.id, activeThread);
  const currentDraft = drafts[draftKey] ?? EMPTY_DRAFT;
  const { text: draft, images } = currentDraft;
  const updateDraft = useCallback((edit: (prev: Draft) => Draft) => {
    setDrafts((all) => editDraft(all, draftKey, edit));
  }, [draftKey]);
  const setDraft = (text: string) => updateDraft((prev) => ({ ...prev, text }));
  const setImages = (edit: (images: PickedImage[]) => PickedImage[]) =>
    updateDraft((prev) => ({ ...prev, images: edit(prev.images) }));

  const detail = embedded && tab !== "list" && !!activeBot && !!conn && botsSupported && runtime.status === "connected";
  useLayoutEffect(() => {
    onDetailChange?.(detail);
    return () => onDetailChange?.(false);
  }, [detail, onDetailChange]);

  useFocusEffect(useCallback(() => {
    if (Platform.OS !== "android" || !detail || activeSheet) return;
    const subscription = BackHandler.addEventListener("hardwareBackPress", () => {
      if (tab === "tasks" && tasksRoute.kind !== "tasks") setTasksRoute({ kind: "tasks" });
      else if (tab === "memory" && memoryRoute.kind !== "memory") setMemoryRoute({ kind: "memory" });
      else setTabState(tab === "chat" ? "list" : tab === "profile" ? "chat" : "profile");
      return true;
    });
    return () => subscription.remove();
  }, [activeSheet, detail, memoryRoute.kind, tab, tasksRoute.kind]));


  // Clear stale session model selection when switching bot or thread.
  const modelScopeKey = `${activeBot?.id ?? ""}:${activeThread?.id ?? ""}`;
  const [prevModelScopeKey, setPrevModelScopeKey] = useState(modelScopeKey);
  if (prevModelScopeKey !== modelScopeKey) {
    setPrevModelScopeKey(modelScopeKey);
    setActiveModelId(undefined);
    setActiveEffort(undefined);
    setModelOptions([]);
  }

  // Clear ensure-primary lock once the primary exists so future resets can re-ensure cleanly.
  useEffect(() => {
    if (activeBot?.threads.some((thread) => thread.isPrimary)) {
      ensuredPrimaryRef.current.delete(activeBot.id);
    }
  }, [activeBot]);

  // Opening a list or profile should not create a thread.
  useEffect(() => {
    if (tab !== "chat" || !activeBot || activeThread || !conn || runtime.status !== "connected") return;
    const ensured = ensuredPrimaryRef.current;
    if (ensured.has(activeBot.id)) return;
    ensured.add(activeBot.id);
    let cancelled = false;
    let settled = false;
    void runAction({ kind: "thread.ensure_primary", botId: activeBot.id })
      .then((res) => {
        settled = true;
        if (!cancelled && res.thread) {
          setSelectedThreadsByBot((prev) => ({ ...prev, [activeBot.id]: res.thread!.id }));
        }
      })
      .catch(() => {
        settled = true;
        ensured.delete(activeBot.id);
      });
    return () => {
      cancelled = true;
      if (!settled) {
        ensured.delete(activeBot.id);
      }
    };
  }, [activeBot, activeThread, conn, runAction, runtime.status, tab]);

  useEffect(() => {
    if (tab !== "chat" || !activeBot || !activeThread || activeThread.unreadCount <= 0) return;
    void runAction({
      kind: "thread.mark_read",
      botId: activeBot.id,
      threadId: activeThread.id,
    }).catch(() => undefined);
  }, [activeBot, activeThread, runAction, tab]);

  const activeSession = useMemo(
    () => (activeThread ? runtime.sessions[activeThread.sessionId] : undefined),
    [activeThread, runtime.sessions],
  );

  const isFeishuReadOnlyThread = Boolean(
    activeThread &&
      (activeThread.channel === "feishu_group" || activeThread.channel === "feishu_p2p"),
  );

  const [nowMs, setNowMs] = useState(() => Date.now());
  useEffect(() => {
    const timer = setInterval(() => setNowMs(Date.now()), 60_000);
    return () => clearInterval(timer);
  }, []);

  const recentAddedMemory = useMemo(() => {
    const ev = activeBot?.recentMemoryEvents?.[0];
    if (!ev || ev.reverted || ev.action !== "added") return undefined;
    if (nowMs - ev.createdAt > 10 * 60_000) return undefined;
    return ev;
  }, [activeBot?.recentMemoryEvents, nowMs]);

  const { active: activeMemories } = useMemo(
    () => splitMobileMemoryItems(activeBot?.memoryItems ?? []),
    [activeBot?.memoryItems],
  );

  const sendMessage = useCallback(
    async () => {
      if (!conn || !activeBot || sending || isFeishuReadOnlyThread) return;
      const body = draft.trim();
      if (!body && images.length === 0) return;
      setSending(true);
      try {
        let targetSessionId = activeThread?.sessionId;
        if (!targetSessionId) {
          const ensured = await runAction({
            kind: "thread.ensure_primary",
            botId: activeBot.id,
          });
          targetSessionId = ensured.thread?.sessionId;
        }
        if (!targetSessionId) {
          toast("未能建立主对话流，请重试");
          return;
        }
        const attachments: Attachment[] = images.map(({ uri: _uri, ...att }) => ({
          ...att,
          mimeType: "image/jpeg" as const,
        }));
        const res = conn.chatSend(
          targetSessionId,
          body,
          attachments.length ? attachments : undefined,
        );
        if (!res.accepted) {
          toast(deliveryFailureText(res));
          return;
        }
        updateDraft((prev) => prev === currentDraft ? EMPTY_DRAFT : prev);
      } catch (err) {
        toast(err instanceof Error ? err.message : "发送失败");
      } finally {
        setSending(false);
      }
    },
    [
      activeBot, activeThread, conn, draft, images, isFeishuReadOnlyThread,
      runAction, sending, updateDraft, currentDraft,
    ],
  );

  const handlePickImage = async () => {
    const picked = await pickFromLibrary(4 - images.length);
    if (picked.status === "selected") {
      setImages((prev) => [...prev, ...picked.images].slice(0, 4));
    } else if (picked.status === "error") {
      toast(picked.message);
    } else if (picked.status === "permission_denied") {
      toast("请在系统设置中允许访问相册");
    }
  };

  const openModelPicker = async () => {
    if (!conn || !activeThread) {
      toast("请先建立对话后再切换模型");
      return;
    }
    setActiveSheet({ kind: "models" });
    setModelLoading(true);
    try {
      const res = await conn.agentModels(activeThread.sessionId);
      setModelOptions(res.models);
      setActiveModelId(res.currentModel ?? activeBot?.model ?? undefined);
      setActiveEffort(res.currentEffort ?? activeBot?.effort ?? undefined);
    } catch (err) {
      toast(err instanceof Error ? err.message : "加载模型列表失败");
    } finally {
      setModelLoading(false);
    }
  };

  const handleSelectSessionModel = async (model: RuntimeAgentModel, effort?: string) => {
    if (!conn || !activeThread) return;
    setModelLoading(true);
    try {
      const res = await conn.setAgentModel(
        activeThread.sessionId,
        model.id,
        effort ?? model.defaultEffort,
      );
      if (!res.ok) throw new Error(res.message ?? "切换模型失败");
      setActiveModelId(res.currentModel ?? model.id);
      setActiveEffort(res.currentEffort ?? effort ?? model.defaultEffort);
      setActiveSheet(null);
      toast(res.message ?? `已切换至 ${model.label}`);
    } catch (err) {
      toast(err instanceof Error ? err.message : "切换模型失败");
    } finally {
      setModelLoading(false);
    }
  };

  const activeTaskCount =
    activeBot?.tasks.filter((t) => t.status === "enabled").length ?? 0;

  const openThread = useCallback(
    (threadId: string) => {
      if (!activeBot) return;
      setSelectedThreadsByBot((prev) => ({ ...prev, [activeBot.id]: threadId }));
      setTabState("chat");
    },
    [activeBot],
  );

  const runReminderAction = useCallback(
    (task: BotTask, action: "complete" | "snooze") => {
      void runAction(
        {
          kind: "task.update",
          botId: task.botId,
          taskId: task.id,
          input: {
            name: null,
            prompt: null,
            kind: null,
            rrule: null,
            // undefined 表示不改时间；完成时只改状态，任务仍留在列表里可恢复。
            runAt:
              action === "snooze"
                ? Math.max(Date.now(), task.nextRunAt ?? task.runAt ?? 0) + 60 * 60_000
                : undefined,
            delivery: null,
            notifyApp: null,
            notifyFeishuChatId: null,
            status: action === "complete" ? "completed" : null,
          },
        },
      )
        .then(() => toast(action === "complete" ? "已标记完成" : "已推迟 1 小时"))
        .catch((e) => toast(e instanceof Error ? e.message : "操作失败"));
    },
    [runAction],
  );

  const openBotSheet = (next: BotSheetState) => setActiveSheet(next);

  // 打开「Harness 与模型源」时向电脑读取一次模型源列表。
  const [modelSources, setModelSources] = useState<ModelSource[]>([]);
  const [modelSourcesLoading, setModelSourcesLoading] = useState(false);
  const [modelSourcesError, setModelSourcesError] = useState<string | null>(null);
  const harnessSheetOpen = activeSheet?.kind === "harness";
  useEffect(() => {
    if (!harnessSheetOpen || !conn) return;
    let cancelled = false;
    const timer = setTimeout(() => {
      if (!conn.supportsModelSources) {
        setModelSources([]);
        setModelSourcesError("电脑端版本较旧，升级后才能在手机上选模型源。");
        return;
      }
      setModelSourcesLoading(true);
      setModelSourcesError(null);
      void conn
        .modelSourceAction({ kind: "list" })
        .then(
          (result) => {
            if (!cancelled) setModelSources(result.sources ?? []);
          },
          (failure: unknown) => {
            if (!cancelled) {
              setModelSourcesError(
                `模型源读取失败：${failure instanceof Error ? failure.message : String(failure)}`,
              );
            }
          },
        )
        .finally(() => {
          if (!cancelled) setModelSourcesLoading(false);
        });
    }, 0);
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [conn, harnessSheetOpen]);
  const bindModelSource = async (option: MobileBotSourceOption): Promise<string> => {
    if (!conn) throw new Error("设备未连接");
    const result = await conn.modelSourceAction({
      kind: "bind",
      sourceId: option.source.id,
      revision: option.source.revision,
      routeId: option.route.id,
      agent: option.agent,
    });
    if (!result.accountId) throw new Error("电脑未返回绑定的账号，请刷新后重试。");
    return result.accountId;
  };
  const sessionStatus = mobileBotWorkingStatus(activeSession?.status);
  const harnessLabel = activeBot ? mobileBotHarnessLabel(activeBot) : "";
  const headerStatus = activeThread && !activeThread.isPrimary
    ? activeThread.chatName || activeThread.title.replace(/^⏰\s*/, "")
    : "主对话";
  const assistant = useMemo(() => ({
    name: activeBot?.name ?? "助理",
    title: activeThread?.channel === "desktop" ? activeThread.title : undefined,
  }), [activeBot?.name, activeThread?.channel, activeThread?.title]);

  const sheetTitle = useMemo(() => {
    switch (activeSheet?.kind) {
      case "bots":
        return "切换或新建助理";
      case "menu":
        return activeBot ? `${activeBot.avatar} ${activeBot.name}` : "个人 Bot 菜单";
      case "threads":
        return "历史对话";
      case "tasks":
        return "定时安排";
      case "taskAction":
        return activeBot?.tasks.find((t) => t.id === activeSheet.taskId)?.name ?? "任务详情";
      case "taskEditor":
        return activeSheet.editingTaskId ? "编辑后台任务" : "新建后台任务";
      case "memory":
        return "长期记忆";
      case "memoryAdd":
        return "记住一条新信息";
      case "memoryAction": {
        const found = activeBot?.memoryItems.find((m) => m.id === activeSheet.itemId);
        return found ? mobileMemoryCategoryLabel(found.category) : "记忆详情";
      }
      case "memoryEdit":
        return "编辑记忆";
      case "memoryMarkdown":
        return "Markdown 记忆文档";
      case "capabilities":
        return "能力与人设";
      case "botEditor":
        return activeSheet.editingBotId ? "编辑助理" : "新建助理";
      case "harness":
        return "切换 Harness";
      case "models":
        return "切换对话模型";
      default:
        return "";
    }
  }, [activeBot, activeSheet]);

  return (
    <View style={[styles.root, detail && { paddingTop: insets.top }]}>
      {!embedded && (
        <Stack.Screen
          options={{
            title: activeBot ? `${activeBot.avatar} ${activeBot.name}` : "个人 Bot",
            headerRight: activeBot
              ? () => (
                  <Pressable
                    accessibilityRole="button"
                    accessibilityLabel="个人 Bot 菜单"
                    onPress={() => setActiveSheet({ kind: "menu" })}
                    style={({ pressed }) => [styles.iconBtn, pressed && styles.pressed]}
                  >
                    <Icon name="ellipsis.circle" size={19} color={palette.text} />
                    {activeBot.unreadProactiveCount > 0 && <View style={styles.unreadDot} />}
                  </Pressable>
                )
              : undefined,
          }}
        />
      )}

      {!conn || runtime.status !== "connected" ? (
        <View style={styles.centerEmpty}>
          <ActivityIndicator color={palette.accent} />
          <Text style={styles.emptyTitle}>正在连接 {host?.name ?? "电脑"}…</Text>
          <Text style={styles.emptySub}>连接后将自动同步你的个人智能体、记忆与后台任务。</Text>
        </View>
      ) : !botsSupported ? (
        <View style={styles.centerEmpty}>
          <Icon name="exclamationmark.triangle.fill" size={28} color={palette.warn} />
          <Text style={styles.emptyTitle}>电脑端暂不支持个人 Bot 模式</Text>
          <Text style={styles.emptySub}>请先将此电脑上的 Prospero 升级到最新版本。</Text>
        </View>
      ) : loading && !activeBot ? (
        <View style={styles.centerEmpty}>
          <ActivityIndicator color={palette.accent} />
          <Text style={styles.emptySub}>正在加载个人智能体…</Text>
        </View>
      ) : error && !activeBot ? (
        <View style={styles.centerEmpty}>
          <Text style={styles.emptyTitle}>{error}</Text>
          <Pressable onPress={() => void refresh()} style={styles.primaryBtn}>
            <Text style={styles.primaryBtnText}>重试</Text>
          </Pressable>
        </View>
      ) : activeBot ? (
        <KeyboardAvoidingView
          style={styles.body}
          behavior={Platform.OS === "ios" ? "padding" : undefined}
          keyboardVerticalOffset={Platform.OS === "ios" ? (detail ? insets.top : 90) : 0}
        >
          {embedded && tab === "chat" && (
            <View style={styles.botTopBar}>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="返回对话列表"
                onPress={() => setTabState("list")}
                style={({ pressed }) => [styles.botBackBtn, pressed && styles.pressed]}
              >
                <Icon name="chevron.left" size={20} color={palette.accent} weight="semibold" />
              </Pressable>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel={`${activeBot.name} 的资料：任务、记忆与设置`}
                onPress={() => setTabState("profile")}
                style={({ pressed }) => [styles.botSelector, pressed && styles.pressed]}
              >
                <View style={styles.botHeaderAvatar}>
                  <Text style={styles.botSelectorAvatar}>{activeBot.avatar}</Text>
                  {activeBot.unreadProactiveCount > 0 && <View style={styles.unreadDot} />}
                </View>
                <View style={styles.botHeaderCopy}>
                  <View style={styles.botHeaderNameRow}>
                    <Text style={styles.botSelectorName} numberOfLines={1}>
                      {activeBot.name}
                    </Text>
                    <Icon name="chevron.right" size={11} color={palette.textFaint} weight="semibold" />
                  </View>
                  <Text
                    style={styles.botSelectorThread}
                    numberOfLines={1}
                  >
                    {headerStatus}
                  </Text>
                </View>
              </Pressable>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="历史对话"
                onPress={() => setActiveSheet({ kind: "threads" })}
                style={({ pressed }) => [styles.iconBtn, pressed && styles.pressed]}
              >
                <Icon name="clock.fill" size={20} color={palette.text} />
              </Pressable>
            </View>
          )}

          {tab === "chat" && activeBot.unreadProactiveCount > 0 && activeBot.latestProactiveNotice && (
            <View style={styles.proactiveBanner}>
              <View style={styles.bannerCopy}>
                <Text style={styles.bannerTitle} numberOfLines={1}>
                  ⏰ {activeBot.latestProactiveNotice.title}
                </Text>
                <Text style={styles.bannerSub} numberOfLines={2}>
                  {activeBot.latestProactiveNotice.summary}
                </Text>
              </View>
              <Pressable
                disabled={bannerBusy}
                onPress={() => {
                  if (bannerBusy) return;
                  setBannerBusy(true);
                  void runAction({
                    kind: "notices.ack",
                    botId: activeBot.id,
                    noticeId: activeBot.latestProactiveNotice?.id ?? null,
                  })
                    .catch((e) => toast(e instanceof Error ? e.message : "操作失败"))
                    .finally(() => setBannerBusy(false));
                }}
                style={styles.bannerBtn}
              >
                <Text style={styles.bannerBtnText}>知道了</Text>
              </Pressable>
            </View>
          )}

          {tab === "chat" && recentAddedMemory && (
            <View style={styles.memoryPill}>
              <Text style={styles.memoryPillText} numberOfLines={1}>
                🧠 已记住：{recentAddedMemory.summary}
              </Text>
              <Pressable
                disabled={bannerBusy}
                onPress={() => {
                  if (bannerBusy) return;
                  setBannerBusy(true);
                  void runAction({
                    kind: "memory.item.delete",
                    botId: activeBot.id,
                    itemId: recentAddedMemory.itemId,
                  })
                    .catch((e) => toast(e instanceof Error ? e.message : "撤销失败"))
                    .finally(() => setBannerBusy(false));
                }}
              >
                <Text style={styles.memoryUndoText}>撤销</Text>
              </Pressable>
            </View>
          )}

          <View style={styles.chatListWrap}>
            {tab === "list" ? (
              <BotListPage
                bots={bots}
                sessions={runtime.sessions}
                nowMs={nowMs}
                bottomInset={insets.bottom}
                onOpenBot={(botId, threadId) => {
                  setSelectedThreadsByBot((prev) => ({ ...prev, [botId]: threadId ?? "" }));
                  const notice = bots.find((bot) => bot.id === botId)?.latestProactiveNotice;
                  if (notice && !notice.read && notice.threadId === threadId) {
                    void runAction({ kind: "notices.ack", botId, noticeId: notice.id }).catch(() => undefined);
                  }
                  setSelectedBotId(botId);
                  setTabState("chat");
                }}
                onNewBot={() => setActiveSheet({ kind: "botEditor", editingBotId: null })}
              />
            ) : tab === "profile" ? (
              <BotProfilePage
                bot={activeBot}
                botCount={bots.length}
                sessions={runtime.sessions}
                nowMs={nowMs}
                modelLabel={activeModelId ?? activeBot.model ?? "默认"}
                onBack={() => setTabState("chat")}
                onOpenTasks={() => {
                  setTasksRoute({ kind: "tasks" });
                  setTabState("tasks");
                }}
                onOpenTask={(task) => {
                  setTasksRoute({ kind: "taskAction", taskId: task.id });
                  setTabState("tasks");
                }}
                onAddTask={() => {
                  setTasksRoute({ kind: "taskEditor", editingTaskId: null });
                  setTabState("tasks");
                }}
                onToggleTask={(task, enabled) => {
                  void runAction({
                    kind: enabled ? "task.resume" : "task.pause",
                    botId: task.botId,
                    taskId: task.id,
                  }).catch((e) => toast(e instanceof Error ? e.message : "操作失败"));
                }}
                onOpenMemory={() => {
                  setMemoryRoute({ kind: "memory" });
                  setTabState("memory");
                }}
                onOpenThreads={() => openBotSheet({ kind: "threads" })}
                onOpenHarness={() => openBotSheet({ kind: "harness" })}
                onOpenModels={() => void openModelPicker()}
                onOpenCapabilities={() => openBotSheet({ kind: "capabilities" })}
                onOpenBots={() => openBotSheet({ kind: "bots" })}
                onOpenNotice={(notice) => {
                  if (!notice.read) {
                    void runAction({
                      kind: "notices.ack",
                      botId: activeBot.id,
                      noticeId: notice.id,
                    }).catch(() => undefined);
                  }
                  openThread(notice.threadId);
                }}
                onOpenThread={(thread) => openThread(thread.id)}
                onCompleteReminder={(task) => runReminderAction(task, "complete")}
                onSnoozeReminder={(task) => runReminderAction(task, "snooze")}
              />
            ) : tab === "tasks" ? (
              <ScrollView
                testID="bot-tasks-page"
                contentContainerStyle={[styles.pageScroll, { paddingBottom: insets.bottom + 24 }]}
                keyboardShouldPersistTaps="handled"
              >
                <BotTasksSheet
                  bot={activeBot}
                  route={tasksRoute}
                  menuBackLabel="资料"
                  accentColor={palette.accent}
                  textFaintColor={palette.textFaint}
                  styles={styles}
                  runAction={runAction}
                  onNavigate={setTasksRoute}
                  onBackToMenu={() => setTabState("profile")}
                  onClose={() => setTasksRoute({ kind: "tasks" })}
                />
              </ScrollView>
            ) : tab === "memory" ? (
              <ScrollView
                testID="bot-memory-page"
                contentContainerStyle={[styles.pageScroll, { paddingBottom: insets.bottom + 24 }]}
                keyboardShouldPersistTaps="handled"
              >
                <BotMemorySheet
                  bot={activeBot}
                  route={memoryRoute}
                  menuBackLabel="资料"
                  accentColor={palette.accent}
                  textFaintColor={palette.textFaint}
                  dangerColor={palette.danger}
                  styles={styles}
                  runAction={runAction}
                  onNavigate={setMemoryRoute}
                  onBackToMenu={() => setTabState("profile")}
                />
              </ScrollView>
            ) : activeThread ? (
              <ChatView
                key={activeThread.sessionId}
                assistant={assistant}
                conn={conn}
                sid={activeThread.sessionId}
                agent={activeBot.agent}
                workingStatus={sessionStatus}
                onInterrupt={() => conn.interrupt(activeThread.sessionId)}
              />
            ) : (
              <ScrollView contentContainerStyle={styles.heroWrap}>
                <Text style={styles.heroAvatar}>{activeBot.avatar}</Text>
                <Text style={styles.heroTitle}>{activeBot.name}</Text>
                <Text style={styles.heroDesc}>
                  {activeBot.description || "有什么可以帮你？"}
                </Text>
              </ScrollView>
            )}
          </View>

          {tab !== "chat" ? null : isFeishuReadOnlyThread ? (
            <View style={[styles.feishuReadOnlyNotice, { paddingBottom: Math.max(insets.bottom, 10) }]}>
              <Text style={styles.feishuReadOnlyText}>此对话仅供查看，请在飞书中回复。</Text>
            </View>
          ) : (
            <BotComposerBar
              key={draftKey}
              styles={styles}
              placeholder={`给 ${activeBot.name} 发消息`}
              draft={draft}
              onChangeDraft={setDraft}
              imageUris={images.map((img) => img.uri)}
              onRemoveImage={(idx) => setImages((prev) => prev.filter((_, i) => i !== idx))}
              onPickImage={() => void handlePickImage()}
              sending={sending}
              onSend={() => void sendMessage()}
              quickPhrases={
                embedded && (!activeThread || activeThread.messageCount === 0) ? QUICK_PHRASES : undefined
              }
              bottomPadding={Math.max(insets.bottom, 8)}
            />
          )}
        </KeyboardAvoidingView>
      ) : null}


      <Sheet
        visible={activeSheet !== null}
        title={sheetTitle}
        contentKey={activeSheet?.kind ?? "none"}
        onClose={() => setActiveSheet(null)}
      >
        {activeSheet?.kind === "menu" && activeBot && (
          <>
            <SheetAction
              label="切换或新建助理"
              detail={`${activeBot.avatar} ${activeBot.name} · 共 ${bots.length} 个`}
              symbol="square.stack.3d.up"
              onPress={() => setActiveSheet({ kind: "bots" })}
            />
            <SheetAction
              label="历史对话"
              detail={
                activeThread?.isPrimary
                  ? `当前：主对话 · 共 ${activeBot.threads.length} 个话题`
                  : `当前：${activeThread?.chatName || activeThread?.title || "话题"}`
              }
              symbol="arrow.triangle.branch"
              onPress={() => setActiveSheet({ kind: "threads" })}
            />
            {!embedded && <SheetAction
              label="后台任务与提醒"
              detail={activeTaskCount > 0 ? `${activeTaskCount} 个运行中` : "定时早报 / 心跳巡检"}
              symbol="clock.fill"
              onPress={() => setActiveSheet({ kind: "tasks" })}
            />}
            {!embedded && <SheetAction
              label="长期记忆"
              detail={`${activeMemories.length} 条记忆卡片与 Markdown 文档`}
              symbol="pin.fill"
              onPress={() => setActiveSheet({ kind: "memory" })}
            />}
            <SheetAction
              label="Harness 与模型源"
              detail={harnessLabel}
              symbol="arrow.up.arrow.down"
              onPress={() => setActiveSheet({ kind: "harness" })}
            />
            <SheetAction
              label="切换对话模型"
              detail={activeModelId ?? activeBot.model ?? activeBot.agent}
              symbol="command"
              onPress={() => void openModelPicker()}
            />
            <SheetAction
              label="能力与人设"
              detail={`自动记忆${activeBot.autoMemory ? "已开" : "已关"} · 飞书${activeBot.feishu.enabled ? "已开启" : "未开启"}`}
              symbol="gearshape.fill"
              onPress={() => setActiveSheet({ kind: "capabilities" })}
            />
          </>
        )}

        {activeSheet?.kind === "threads" && activeBot && (
          <BotThreadsSheet
            bot={activeBot}
            activeThread={activeThread}
            accentColor={palette.accent}
            dangerColor={palette.danger}
            styles={styles}
            runAction={runAction}
            onSelectThread={openThread}
            onClearSelectedThread={(botId) =>
              setSelectedThreadsByBot((prev) => {
                const next = { ...prev };
                delete next[botId];
                return next;
              })
            }
            onBack={embedded ? undefined : () => setActiveSheet({ kind: "menu" })}
            onClose={() => setActiveSheet(null)}
          />
        )}

        {(activeSheet?.kind === "tasks" ||
          activeSheet?.kind === "taskAction" ||
          activeSheet?.kind === "taskEditor") &&
          activeBot && (
            <BotTasksSheet
              bot={activeBot}
              route={activeSheet}
              accentColor={palette.accent}
              textFaintColor={palette.textFaint}
              styles={styles}
              runAction={runAction}
              onNavigate={setActiveSheet}
              onBackToMenu={() => setActiveSheet({ kind: "menu" })}
              onClose={() => setActiveSheet(null)}
            />
          )}

        {(activeSheet?.kind === "memory" ||
          activeSheet?.kind === "memoryAdd" ||
          activeSheet?.kind === "memoryAction" ||
          activeSheet?.kind === "memoryEdit" ||
          activeSheet?.kind === "memoryMarkdown") &&
          activeBot && (
            <BotMemorySheet
              bot={activeBot}
              route={activeSheet}
              accentColor={palette.accent}
              textFaintColor={palette.textFaint}
              dangerColor={palette.danger}
              styles={styles}
              runAction={runAction}
              onNavigate={setActiveSheet}
              onBackToMenu={() => setActiveSheet({ kind: "menu" })}
            />
          )}

        {(activeSheet?.kind === "bots" ||
          activeSheet?.kind === "capabilities" ||
          activeSheet?.kind === "botEditor" ||
          activeSheet?.kind === "harness" ||
          activeSheet?.kind === "models") && (
          <BotEditorSheet
            bots={bots}
            activeBot={activeBot}
            route={activeSheet}
            modelLoading={modelLoading}
            modelOptions={modelOptions}
            activeModelId={activeModelId}
            activeEffort={activeEffort}
            accentColor={palette.accent}
            textFaintColor={palette.textFaint}
            styles={styles}
            runAction={runAction}
            onSelectBot={(botId) => {
              setSelectedBotId(botId);
              setTabState("chat");
            }}
            onSelectSessionModel={handleSelectSessionModel}
            modelSources={modelSources}
            modelSourcesLoading={modelSourcesLoading}
            modelSourcesError={modelSourcesError}
            onBindModelSource={conn?.supportsModelSources ? bindModelSource : undefined}
            onHarnessChanged={(botId) =>
              setSelectedThreadsByBot((prev) => {
                const next = { ...prev };
                delete next[botId];
                return next;
              })
            }
            onNavigate={setActiveSheet}
            onBackToMenu={() => setActiveSheet({ kind: "menu" })}
            onClose={() => setActiveSheet(null)}
          />
        )}
      </Sheet>
    </View>
  );
}
