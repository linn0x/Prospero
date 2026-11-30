import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import {
  ActivityIndicator,
  Image,
  KeyboardAvoidingView,
  Platform,
  Pressable,
  ScrollView,
  Text,
  TextInput,
  View,
} from "react-native";
import { Stack } from "expo-router";
import { useSafeAreaInsets } from "react-native-safe-area-context";
import type { Attachment, PublicBot, S2CMessage } from "@prospero/protocol";
import { ChatView } from "@/components/ChatView";
import { Icon } from "@/components/Icon";
import { Sheet, SheetAction } from "@/components/Sheet";
import { toast } from "@/components/Toast";
import { VoiceButton } from "@/components/VoiceButton";
import { pickFromLibrary, type PickedImage } from "@/lib/attach";
import {
  mobileBotWorkingStatus,
  mobileMemoryCategoryLabel,
  sortMobileBotThreads,
  splitMobileMemoryItems,
} from "@/lib/bot-helpers";
import { deliveryFailureText } from "@/lib/outbound-queue";
import { useMobileTheme } from "@/lib/theme";
import { useMobileBots } from "@/lib/use-bots";
import { useHostConnection } from "@/lib/use-host-connection";
import { appendVoiceTranscript } from "@/lib/voice-input";
import { BotEditorSheet, type BotEditorSheetRoute } from "./bots/BotEditorSheet";
import { BotMemorySheet, type MemorySheetRoute } from "./bots/BotMemorySheet";
import { BotTasksSheet, type TaskSheetRoute } from "./bots/BotTasksSheet";
import { BotThreadsSheet } from "./bots/BotThreadsSheet";
import { useBotWorkbenchStyles } from "./bots/styles";

type RuntimeAgentModel = Extract<S2CMessage, { type: "agent.models" }>["models"][number];

type BotSheetState =
  | { kind: "menu" }
  | { kind: "threads" }
  | TaskSheetRoute
  | MemorySheetRoute
  | BotEditorSheetRoute
  | null;

const STARTER_PROMPTS = [
  "帮我梳理今天的核心事项与优先级",
  "结合我的长期记忆，整理一份重点简报",
  "帮我定一个每天早上 8 点的日报提醒",
];

export function MobileBotWorkbench({
  hostId,
  embedded = false,
  onBotUnreadChange,
}: {
  hostId: string | undefined;
  embedded?: boolean;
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

  const [draft, setDraft] = useState("");
  const [images, setImages] = useState<PickedImage[]>([]);
  const [sending, setSending] = useState(false);
  const [bannerBusy, setBannerBusy] = useState(false);

  const [modelLoading, setModelLoading] = useState(false);
  const [modelOptions, setModelOptions] = useState<RuntimeAgentModel[]>([]);
  const [activeModelId, setActiveModelId] = useState<string | undefined>(undefined);
  const [activeEffort, setActiveEffort] = useState<string | undefined>(undefined);

  const ensuredPrimaryRef = useRef<Set<string>>(new Set());

  // Reset per-host workbench state whenever active host changes.
  useEffect(() => {
    setSelectedBotId("master");
    setSelectedThreadsByBot({});
    setActiveSheet(null);
    setDraft("");
    setImages([]);
    setActiveModelId(undefined);
    setActiveEffort(undefined);
    setModelOptions([]);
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
      sorted[0]
    );
  }, [activeBot, selectedThreadsByBot]);

  // Clear stale session model selection when switching bot or thread.
  useEffect(() => {
    setActiveModelId(undefined);
    setActiveEffort(undefined);
    setModelOptions([]);
  }, [activeBot?.id, activeThread?.id]);

  // Clear ensure-primary lock once threads exist so future resets can re-ensure cleanly.
  useEffect(() => {
    if (activeBot && activeBot.threads.length > 0) {
      ensuredPrimaryRef.current.delete(activeBot.id);
    }
  }, [activeBot]);

  // Ensure Primary Thread on entering a Bot without threads.
  useEffect(() => {
    if (!activeBot || activeThread || !conn || runtime.status !== "connected") return;
    if (ensuredPrimaryRef.current.has(activeBot.id)) return;
    ensuredPrimaryRef.current.add(activeBot.id);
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
        ensuredPrimaryRef.current.delete(activeBot.id);
      });
    return () => {
      cancelled = true;
      if (!settled) {
        ensuredPrimaryRef.current.delete(activeBot.id);
      }
    };
  }, [activeBot, activeThread, conn, runAction, runtime.status]);

  useEffect(() => {
    if (!activeBot || !activeThread || activeThread.unreadCount <= 0) return;
    void runAction({
      kind: "thread.mark_read",
      botId: activeBot.id,
      threadId: activeThread.id,
    }).catch(() => undefined);
  }, [activeBot, activeThread, runAction]);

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
    async (explicitText?: string) => {
      if (!conn || !activeBot || sending || isFeishuReadOnlyThread) return;
      const body = (explicitText ?? draft).trim();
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
          if (ensured.thread) {
            setSelectedThreadsByBot((prev) => ({
              ...prev,
              [activeBot.id]: ensured.thread!.id,
            }));
          }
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
        if (explicitText === undefined) setDraft("");
        setImages([]);
      } catch (err) {
        toast(err instanceof Error ? err.message : "发送失败");
      } finally {
        setSending(false);
      }
    },
    [activeBot, activeThread, conn, draft, images, isFeishuReadOnlyThread, runAction, sending],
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

  const sheetTitle = useMemo(() => {
    switch (activeSheet?.kind) {
      case "bots":
        return "切换或新建 Bot";
      case "menu":
        return activeBot ? `${activeBot.avatar} ${activeBot.name}` : "个人 Bot 菜单";
      case "threads":
        return "主对话与分支话题";
      case "tasks":
        return "后台任务与提醒";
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
        return activeSheet.editingBotId ? "编辑个人 Bot" : "新建专职子 Bot";
      case "models":
        return "切换对话模型";
      default:
        return "";
    }
  }, [activeBot, activeSheet]);

  return (
    <View style={styles.root}>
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
          keyboardVerticalOffset={Platform.OS === "ios" ? (embedded ? 128 : 90) : 0}
        >
          {embedded && (
            <View style={styles.botTopBar}>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="切换个人 Bot"
                onPress={() => setActiveSheet({ kind: "bots" })}
                style={({ pressed }) => [styles.botSelector, pressed && styles.pressed]}
              >
                <Text style={styles.botSelectorAvatar}>{activeBot.avatar}</Text>
                <Text style={styles.botSelectorName} numberOfLines={1}>
                  {activeBot.name}
                </Text>
                {activeThread && !activeThread.isPrimary && (
                  <Text style={styles.botSelectorThread} numberOfLines={1}>
                    · {activeThread.chatName || activeThread.title}
                  </Text>
                )}
                <Icon name="chevron.down" size={11} color={palette.textDim} />
              </Pressable>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="个人 Bot 菜单"
                onPress={() => setActiveSheet({ kind: "menu" })}
                style={({ pressed }) => [styles.iconBtn, pressed && styles.pressed]}
              >
                <Icon name="ellipsis.circle" size={19} color={palette.text} />
                {activeBot.unreadProactiveCount > 0 && <View style={styles.unreadDot} />}
              </Pressable>
            </View>
          )}

          {activeBot.unreadProactiveCount > 0 && activeBot.latestProactiveNotice && (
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

          {recentAddedMemory && (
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
            {activeThread ? (
              <ChatView
                conn={conn}
                sid={activeThread.sessionId}
                agent={activeBot.agent}
                workingStatus={mobileBotWorkingStatus(activeSession?.status)}
                onInterrupt={() => conn.interrupt(activeThread.sessionId)}
              />
            ) : (
              <ScrollView contentContainerStyle={styles.heroWrap}>
                <Text style={styles.heroAvatar}>{activeBot.avatar}</Text>
                <Text style={styles.heroTitle}>{activeBot.name}</Text>
                <Text style={styles.heroDesc}>
                  {activeBot.description || "永续对话 · 主动记忆 · 后台定时提醒"}
                </Text>
                <View style={styles.starterGrid}>
                  {STARTER_PROMPTS.map((p) => (
                    <Pressable
                      key={p}
                      onPress={() => void sendMessage(p)}
                      style={({ pressed }) => [styles.starterCard, pressed && styles.pressed]}
                    >
                      <Text style={styles.starterText}>{p}</Text>
                    </Pressable>
                  ))}
                </View>
              </ScrollView>
            )}
          </View>

          {isFeishuReadOnlyThread ? (
            <View style={[styles.feishuReadOnlyNotice, { paddingBottom: Math.max(insets.bottom, 10) }]}>
              <Text style={styles.feishuReadOnlyText}>
                当前为飞书 IM 同步只读会话，请直接在飞书聊天框内发送消息，桌面与手机端将实时同步。
              </Text>
            </View>
          ) : (
            <View style={[styles.composerBox, { paddingBottom: Math.max(insets.bottom, 8) }]}>
              {images.length > 0 && (
                <ScrollView horizontal showsHorizontalScrollIndicator={false} style={styles.thumbStrip}>
                  {images.map((img, idx) => (
                    <View key={`${img.uri}-${String(idx)}`} style={styles.thumbWrap}>
                      <Image source={{ uri: img.uri }} style={styles.thumbImg} />
                      <Pressable
                        onPress={() => setImages((prev) => prev.filter((_, i) => i !== idx))}
                        style={styles.thumbRemove}
                      >
                        <Icon name="xmark" size={10} color="#fff" />
                      </Pressable>
                    </View>
                  ))}
                </ScrollView>
              )}
              <View style={styles.composerRow}>
                <VoiceButton
                  onTranscript={(transcript) =>
                    setDraft((current) => appendVoiceTranscript(current, transcript))
                  }
                />
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel="添加图片"
                  onPress={() => void handlePickImage()}
                  style={({ pressed }) => [styles.iconActionBtn, pressed && styles.pressed]}
                >
                  <Icon name="photo" size={18} color={palette.textDim} />
                </Pressable>
                <TextInput
                  style={styles.composerInput}
                  value={draft}
                  onChangeText={setDraft}
                  placeholder={`对 ${activeBot.name} 说点什么…`}
                  placeholderTextColor={palette.textFaint}
                  multiline
                  maxLength={8000}
                />
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel="发送"
                  disabled={sending || (!draft.trim() && images.length === 0)}
                  onPress={() => void sendMessage()}
                  style={({ pressed }) => [
                    styles.sendBtn,
                    (sending || (!draft.trim() && images.length === 0)) && styles.sendBtnDisabled,
                    pressed && styles.pressed,
                  ]}
                >
                  {sending ? (
                    <ActivityIndicator size="small" color={palette.onAccent} />
                  ) : (
                    <Icon name="arrow.up" size={16} color={palette.onAccent} weight="bold" />
                  )}
                </Pressable>
              </View>
            </View>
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
              label="切换或新建 Bot"
              detail={`${activeBot.avatar} ${activeBot.name} · 共 ${bots.length} 个`}
              symbol="square.stack.3d.up"
              onPress={() => setActiveSheet({ kind: "bots" })}
            />
            <SheetAction
              label="分支话题"
              detail={
                activeThread?.isPrimary
                  ? `当前：主对话 · 共 ${activeBot.threads.length} 个话题`
                  : `当前：${activeThread?.chatName || activeThread?.title || "话题"}`
              }
              symbol="arrow.triangle.branch"
              onPress={() => setActiveSheet({ kind: "threads" })}
            />
            <SheetAction
              label="后台任务与提醒"
              detail={activeTaskCount > 0 ? `${activeTaskCount} 个运行中` : "定时早报 / 心跳巡检"}
              symbol="clock.fill"
              onPress={() => setActiveSheet({ kind: "tasks" })}
            />
            <SheetAction
              label="长期记忆"
              detail={`${activeMemories.length} 条记忆卡片与 Markdown 文档`}
              symbol="pin.fill"
              onPress={() => setActiveSheet({ kind: "memory" })}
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
            onSelectThread={(threadId) =>
              setSelectedThreadsByBot((prev) => ({
                ...prev,
                [activeBot.id]: threadId,
              }))
            }
            onClearSelectedThread={(botId) =>
              setSelectedThreadsByBot((prev) => {
                const next = { ...prev };
                delete next[botId];
                return next;
              })
            }
            onBack={() => setActiveSheet({ kind: "menu" })}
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
            onSelectBot={setSelectedBotId}
            onSelectSessionModel={handleSelectSessionModel}
            onNavigate={setActiveSheet}
            onBackToMenu={() => setActiveSheet({ kind: "menu" })}
            onClose={() => setActiveSheet(null)}
          />
        )}
      </Sheet>
    </View>
  );
}
