import { Pressable, ScrollView, StyleSheet, Text, View } from "react-native";
import type { PublicBot, SessionInfo } from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import {
  formatMobileDayClock,
  formatMobileThreadPreview,
  mobileBotWorkingStatus,
  sortMobileBotThreads,
} from "@/lib/bot-helpers";
import { createThemedStyles, useMobileTheme } from "@/lib/theme";

/**
 * 助理模式的首页：Bot 列表。每个 Bot 是一行会话，像聊天软件的会话列表，
 * 点进去就是和它的对话。
 */
export function BotListPage({
  bots,
  sessions,
  nowMs,
  bottomInset,
  onOpenBot,
  onNewBot,
}: {
  bots: readonly PublicBot[];
  sessions: Record<string, SessionInfo>;
  nowMs: number;
  bottomInset: number;
  onOpenBot: (botId: string) => void;
  onNewBot: () => void;
}) {
  const styles = useStyles();
  const { palette } = useMobileTheme();
  // 主助理固定在最前，其余按最近活动排序。
  const rows = bots
    .map((bot) => {
      const thread = sortMobileBotThreads(bot.threads)[0];
      const lastActive = Math.max(bot.updatedAt ?? 0, ...bot.threads.map((item) => item.updatedAt));
      const working = Boolean(
        bot.threads.some((item) => mobileBotWorkingStatus(sessions[item.sessionId]?.status)),
      );
      const unread =
        bot.unreadProactiveCount + bot.threads.reduce((sum, item) => sum + item.unreadCount, 0);
      const preview = bot.latestProactiveNotice && bot.unreadProactiveCount > 0
        ? `${bot.latestProactiveNotice.title}：${bot.latestProactiveNotice.summary}`
        : thread && thread.messageCount > 0
          ? formatMobileThreadPreview(thread)
          : bot.description || "发条消息开始对话";
      return { bot, lastActive, working, unread, preview, hasActivity: Boolean(thread?.messageCount) };
    })
    .sort((a, b) => {
      if ((a.bot.kind === "master") !== (b.bot.kind === "master")) return a.bot.kind === "master" ? -1 : 1;
      return b.lastActive - a.lastActive;
    });

  return (
    <ScrollView
      testID="bot-list-page"
      contentContainerStyle={[styles.scroll, { paddingBottom: bottomInset + 24 }]}
      showsVerticalScrollIndicator={false}
    >
      <View style={styles.header}>
        <Text style={styles.largeTitle}>助理</Text>
        <Pressable
          accessibilityRole="button"
          accessibilityLabel="新建 Bot"
          hitSlop={6}
          onPress={onNewBot}
          style={({ pressed }) => [styles.newButton, pressed && styles.pressed]}
        >
          <Icon name="plus" size={18} color={palette.accent} weight="semibold" />
        </Pressable>
      </View>

      {rows.map(({ bot, lastActive, working, unread, preview, hasActivity }, index) => (
        <Pressable
          key={bot.id}
          accessibilityRole="button"
          accessibilityLabel={`${bot.name}${unread > 0 ? `，${unread} 条未读` : ""}`}
          accessibilityHint="打开和这个 Bot 的对话"
          onPress={() => onOpenBot(bot.id)}
          style={({ pressed }) => [styles.row, pressed && styles.rowPressed]}
        >
          <View style={styles.avatar}>
            <Text style={styles.avatarEmoji}>{bot.avatar}</Text>
          </View>
          <View style={[styles.rowBody, index > 0 && styles.rowBodyDivider]}>
            <View style={styles.rowHead}>
              <Text style={styles.name} numberOfLines={1}>
                {bot.name}
              </Text>
              {hasActivity && <Text style={styles.time}>{formatMobileDayClock(lastActive, nowMs)}</Text>}
              <Icon name="chevron.right" size={12} color={palette.textFaint} weight="semibold" />
            </View>
            <View style={styles.rowFoot}>
              <Text style={[styles.preview, working && { color: palette.accent }]} numberOfLines={2}>
                {working ? "正在处理…" : preview}
              </Text>
              {unread > 0 && (
                <View style={styles.badge}>
                  <Text style={styles.badgeText}>{unread > 99 ? "99+" : String(unread)}</Text>
                </View>
              )}
            </View>
          </View>
        </Pressable>
      ))}

      <Text style={styles.footer}>
        每个 Bot 有自己的对话、记忆和例行任务。点右上角的加号，新建一个专门负责某类事的 Bot。
      </Text>
    </ScrollView>
  );
}

const useStyles = createThemedStyles((palette) =>
  StyleSheet.create({
    scroll: { paddingTop: 4 },
    header: {
      flexDirection: "row",
      alignItems: "center",
      justifyContent: "space-between",
      paddingHorizontal: 20,
      paddingBottom: 8,
    },
    largeTitle: { color: palette.text, fontSize: 34, fontWeight: "700", letterSpacing: 0.4 },
    newButton: {
      width: 36,
      height: 36,
      borderRadius: 18,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.surface,
    },
    pressed: { opacity: 0.5 },
    row: { flexDirection: "row", alignItems: "center", gap: 12, paddingLeft: 20 },
    rowPressed: { backgroundColor: palette.surface },
    avatar: {
      width: 56,
      height: 56,
      borderRadius: 28,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.surface,
    },
    avatarEmoji: { fontSize: 28 },
    rowBody: { flex: 1, minWidth: 0, minHeight: 78, justifyContent: "center", gap: 2, paddingRight: 20, paddingVertical: 10 },
    rowBodyDivider: { borderTopWidth: StyleSheet.hairlineWidth, borderTopColor: palette.border },
    rowHead: { flexDirection: "row", alignItems: "center", gap: 6 },
    name: { flex: 1, color: palette.text, fontSize: 17, fontWeight: "600" },
    time: { color: palette.textFaint, fontSize: 15, fontVariant: ["tabular-nums"] },
    rowFoot: { flexDirection: "row", alignItems: "flex-start", gap: 8 },
    preview: { flex: 1, color: palette.textDim, fontSize: 15, lineHeight: 20 },
    badge: {
      minWidth: 20,
      height: 20,
      paddingHorizontal: 6,
      borderRadius: 10,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.accent,
    },
    badgeText: { color: palette.onAccent, fontSize: 12, fontWeight: "700", fontVariant: ["tabular-nums"] },
    footer: {
      color: palette.textFaint,
      fontSize: 13,
      lineHeight: 18,
      paddingHorizontal: 20,
      paddingTop: 18,
    },
  }),
);
