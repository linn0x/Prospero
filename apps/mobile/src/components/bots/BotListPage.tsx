import { useMemo, useState } from "react";
import { FlatList, Pressable, StyleSheet, Text, TextInput, View } from "react-native";
import type { PublicBot, SessionInfo } from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import { formatMobileDayClock, mobileBotWorkingStatus } from "@/lib/bot-helpers";
import { conversationLinks, type ConversationLink } from "@/lib/assistant-list";
import { createThemedStyles, useMobileTheme } from "@/lib/theme";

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
  onOpenBot: (botId: string, threadId?: string) => void;
  onNewBot: () => void;
}) {
  const styles = useStyles();
  const { palette } = useMobileTheme();
  const [query, setQuery] = useState("");
  const [searching, setSearching] = useState(false);
  const { assistants, recent } = useMemo(() => conversationLinks(bots, query), [bots, query]);
  const rows = useMemo(() => [...assistants, ...recent], [assistants, recent]);
  const renderRow = ({ item, index }: { item: ConversationLink; index: number }) => {
    const { bot, thread, title, updated, unread, preview } = item;
    const primary = index < assistants.length;
    const divider = primary ? index > (rows[0]?.bot.kind === "master" ? 1 : 0) : index > assistants.length;
    const master = primary && bot.kind === "master";
    const reminder = thread?.title.startsWith("⏰ ");
    const status = thread && mobileBotWorkingStatus(sessions[thread.sessionId]?.status);
    const summary =
      status === "waiting_approval" || status === "waiting_input" ? "等你确认" : status ? "正在回复…" : preview;
    return (
      <>
        {index === assistants.length && (
          <Text accessibilityRole="header" style={styles.section}>
            最近对话
          </Text>
        )}
        <Pressable
          accessibilityRole="button"
          accessibilityLabel={[title, !primary && bot.name, unread > 0 && `${unread} 条未读`, summary]
            .filter(Boolean)
            .join("，")}
          onPress={() => onOpenBot(bot.id, thread?.id)}
          style={({ pressed }) => [styles.row, master && styles.featured, pressed && styles.pressed]}
        >
          <View style={[styles.avatar, master && styles.featuredAvatar, !primary && styles.threadIcon]}>
            {primary ? (
              <Text maxFontSizeMultiplier={1.25} style={styles.avatarText}>
                {bot.avatar}
              </Text>
            ) : (
              <Icon
                name={reminder ? "bell.fill" : "bubble.left.and.text.bubble.right"}
                size={19}
                color={reminder ? palette.accent : palette.textDim}
              />
            )}
          </View>
          <View style={[styles.body, divider && styles.divider]}>
            <View style={styles.line}>
              <Text style={[styles.title, master && styles.featuredTitle]} numberOfLines={1}>
                {title}
              </Text>
              {updated > 0 && <Text style={styles.time}>{formatMobileDayClock(updated, nowMs)}</Text>}
            </View>
            <View style={styles.line}>
              <Text style={[styles.preview, !!status && styles.live]} numberOfLines={1}>
                {!primary && bot.kind !== "master" ? bot.name + " · " : ""}
                {summary}
              </Text>
              {unread > 0 && (
                <View style={styles.badge}>
                  <Text style={styles.badgeText}>{unread > 99 ? "99+" : unread}</Text>
                </View>
              )}
            </View>
          </View>
        </Pressable>
      </>
    );
  };
  return (
    <FlatList
      testID="bot-list-page"
      contentContainerStyle={[styles.scroll, { paddingBottom: bottomInset + 24 }]}
      data={rows}
      keyboardShouldPersistTaps="handled"
      keyboardDismissMode="on-drag"
      keyExtractor={({ bot, thread }) => JSON.stringify([bot.id, thread?.id])}
      renderItem={renderRow}
      ListHeaderComponent={
        <View style={styles.header}>
          {searching ? (
            <>
              <View style={styles.search}>
                <Icon name="magnifyingglass" size={17} color={palette.textFaint} />
                <TextInput
                  autoFocus
                  autoCorrect={false}
                  autoCapitalize="none"
                  returnKeyType="search"
                  style={styles.input}
                  placeholder="搜索助理和对话"
                  accessibilityLabel="搜索助理和对话"
                  placeholderTextColor={palette.textFaint}
                  value={query}
                  onChangeText={setQuery}
                />
              </View>
              <Pressable
                accessibilityRole="button"
                onPress={() => {
                  setQuery("");
                  setSearching(false);
                }}
                style={styles.action}
              >
                <Text style={styles.cancel}>取消</Text>
              </Pressable>
            </>
          ) : (
            <>
              <Text accessibilityRole="header" style={styles.heading}>
                对话
              </Text>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="搜索对话"
                onPress={() => setSearching(true)}
                style={({ pressed }) => [styles.action, pressed && styles.pressed]}
              >
                <Icon name="magnifyingglass" size={21} color={palette.text} />
              </Pressable>
              <Pressable
                accessibilityRole="button"
                accessibilityLabel="新建助理"
                onPress={onNewBot}
                style={({ pressed }) => [styles.action, pressed && styles.pressed]}
              >
                <View style={styles.add}>
                  <Icon name="plus" size={19} color={palette.bg} weight="semibold" />
                </View>
              </Pressable>
            </>
          )}
        </View>
      }
      ListEmptyComponent={<Text style={styles.empty}>{query.trim() ? "没有匹配的助理或对话" : "暂无对话"}</Text>}
    />
  );
}

const useStyles = createThemedStyles((palette) =>
  StyleSheet.create({
    scroll: { width: "100%", alignSelf: "center", maxWidth: 760, paddingHorizontal: 18, paddingTop: 12 },
    header: { flexDirection: "row", alignItems: "center", marginBottom: 16, minHeight: 48 },
    heading: { flex: 1, color: palette.text, fontSize: 30, fontWeight: "700", letterSpacing: -0.6 },
    action: { minWidth: 46, minHeight: 46, alignItems: "center", justifyContent: "center" },
    add: {
      width: 33,
      height: 33,
      borderRadius: 18,
      backgroundColor: palette.text,
      alignItems: "center",
      justifyContent: "center",
    },
    search: {
      flex: 1,
      flexDirection: "row",
      alignItems: "center",
      backgroundColor: palette.surface,
      borderRadius: 14,
      paddingHorizontal: 12,
      gap: 8,
    },
    input: { flex: 1, minWidth: 0, minHeight: 46, fontSize: 16, color: palette.text },
    cancel: { color: palette.textDim, paddingLeft: 10, fontSize: 15 },
    empty: { color: palette.textDim, textAlign: "center", marginTop: 60, fontSize: 15 },
    section: { color: palette.textDim, fontSize: 14, fontWeight: "600", marginTop: 24, marginBottom: 5 },
    row: { flexDirection: "row", alignItems: "center", paddingHorizontal: 4, gap: 13, borderRadius: 16 },
    featured: {
      backgroundColor: palette.surface,
      paddingHorizontal: 14,
      paddingVertical: 6,
      borderRadius: 22,
      borderCurve: "continuous",
      marginBottom: 6,
    },
    pressed: { opacity: 0.58 },
    avatar: {
      width: 46,
      height: 46,
      borderRadius: 23,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.surface,
    },
    featuredAvatar: { backgroundColor: palette.accentBg, width: 50, height: 50, borderRadius: 25 },
    avatarText: { fontSize: 24 },
    threadIcon: { width: 40, height: 40, borderRadius: 20 },
    body: { flex: 1, minWidth: 0, minHeight: 74, paddingVertical: 13, justifyContent: "center", gap: 5 },
    divider: { borderTopColor: palette.border, borderTopWidth: StyleSheet.hairlineWidth },
    line: { flexDirection: "row", alignItems: "center", gap: 10 },
    title: { flex: 1, color: palette.text, fontSize: 16, fontWeight: "600" },
    featuredTitle: { fontSize: 18, fontWeight: "700" },
    preview: { flex: 1, color: palette.textDim, fontSize: 14, lineHeight: 20 },
    live: { color: palette.accent },
    time: { fontSize: 12, color: palette.textFaint, fontVariant: ["tabular-nums"] },
    badge: {
      minWidth: 19,
      height: 19,
      borderRadius: 10,
      alignItems: "center",
      justifyContent: "center",
      paddingHorizontal: 5,
      backgroundColor: palette.accent,
    },
    badgeText: { color: palette.onAccent, fontSize: 11, fontWeight: "700" },
  }),
);
