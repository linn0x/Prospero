import { useMemo } from "react";
import { Pressable, Text, View } from "react-native";
import type { BotProactiveNotice, BotTask, BotThread, PublicBot, SessionInfo } from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import {
  buildMobileBotToday,
  formatMobileClock,
  formatMobileDayClock,
  formatMobileNextRunRelative,
  formatMobileThreadPreview,
} from "@/lib/bot-helpers";
import { useMobileTheme } from "@/lib/theme";
import { GroupedRow as Row, GroupedSection as Section, useGroupedStyles } from "./grouped-list";

/** 资料页只列出提醒、更新和需要用户回应的对话。 */
export function BotTodaySections({
  bot,
  sessions,
  nowMs,
  onOpenTask,
  onOpenNotice,
  onOpenThread,
  onCompleteReminder,
  onSnoozeReminder,
}: {
  bot: PublicBot;
  sessions: Record<string, SessionInfo>;
  nowMs: number;
  onOpenTask: (task: BotTask) => void;
  onOpenNotice: (notice: BotProactiveNotice) => void;
  onOpenThread: (thread: BotThread) => void;
  onCompleteReminder: (task: BotTask) => void;
  onSnoozeReminder: (task: BotTask) => void;
}) {
  const styles = useGroupedStyles();
  const { palette } = useMobileTheme();
  const today = useMemo(() => buildMobileBotToday(bot, nowMs), [bot, nowMs]);
  const waiting = bot.threads.filter((thread) => {
    const status = sessions[thread.sessionId]?.status;
    return status === "waiting_input" || status === "waiting_approval";
  });
  return (
    <>
      {today.reminders.length > 0 && (
        <Section title="提醒" styles={styles}>
          {today.reminders.map((task, index) => {
            const due = task.nextRunAt ?? task.runAt ?? nowMs;
            return (
              <Row key={task.id} first={index === 0} styles={styles} onPress={() => onOpenTask(task)}>
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel={`完成提醒 ${task.name}`}
                  hitSlop={10}
                  onPress={() => onCompleteReminder(task)}
                  style={({ pressed }) => pressed && styles.pressed}
                >
                  <Icon name="circle" size={24} color={palette.textFaint} />
                </Pressable>
                <View style={styles.rowBody}>
                  <Text style={styles.rowTitle} numberOfLines={2}>
                    {task.name}
                  </Text>
                  <Text style={[styles.rowMeta, { color: palette.accent }]}>
                    {formatMobileClock(due)} · {formatMobileNextRunRelative(due)}
                  </Text>
                </View>
                <Pressable
                  accessibilityRole="button"
                  accessibilityLabel={`将提醒 ${task.name} 推迟 1 小时`}
                  hitSlop={8}
                  onPress={() => onSnoozeReminder(task)}
                  style={({ pressed }) => pressed && styles.pressed}
                >
                  <Text style={styles.textButton}>推迟</Text>
                </Pressable>
              </Row>
            );
          })}
        </Section>
      )}

      {today.results.length > 0 && (
        <Section title="最近更新" styles={styles}>
          {today.results.map((notice, index) => (
            <Row key={notice.id} first={index === 0} styles={styles} onPress={() => onOpenNotice(notice)}>
              <View style={[styles.unreadDot, notice.read && styles.unreadDotHidden]} />
              <View style={styles.rowBody}>
                <View style={styles.rowHead}>
                  <Text style={styles.rowTitle} numberOfLines={1}>
                    {notice.title}
                  </Text>
                  <Text style={styles.rowTime}>{formatMobileDayClock(notice.createdAt, nowMs)}</Text>
                </View>
                <Text style={styles.rowSub} numberOfLines={2}>
                  {notice.summary}
                </Text>
              </View>
              <Icon name="chevron.right" size={13} color={palette.textFaint} weight="semibold" />
            </Row>
          ))}
        </Section>
      )}

      {waiting.length > 0 && (
        <Section title="等你回应" styles={styles}>
          {waiting.map((thread, index) => (
            <Row key={thread.id} first={index === 0} styles={styles} onPress={() => onOpenThread(thread)}>
              <View style={styles.iconTile}>
                <Icon name="bubble.left.and.text.bubble.right" size={17} color={palette.accent} />
              </View>
              <View style={styles.rowBody}>
                <View style={styles.rowHead}>
                  <Text style={styles.rowTitle} numberOfLines={1}>
                    {thread.isPrimary ? "主对话" : thread.chatName || thread.title}
                  </Text>
                  <Text style={styles.rowTime}>
                    {sessions[thread.sessionId]?.status === "waiting_approval" ? "待确认" : "待回复"}
                  </Text>
                </View>
                <Text style={styles.rowSub} numberOfLines={1}>
                  {formatMobileThreadPreview(thread)}
                </Text>
              </View>
              <Icon name="chevron.right" size={13} color={palette.textFaint} weight="semibold" />
            </Row>
          ))}
        </Section>
      )}

    </>
  );
}
