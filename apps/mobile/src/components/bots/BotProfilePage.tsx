import { Pressable, ScrollView, StyleSheet, Switch, Text, View } from "react-native";
import type { BotProactiveNotice, BotTask, BotThread, PublicBot, SessionInfo } from "@prospero/protocol";
import { Icon, type IconName } from "@/components/Icon";
import {
  formatMobileBotSchedule,
  formatMobileNextRunRelative,
  mobileBotHarnessLabel,
  mobileMemoryCategoryLabel,
  splitMobileMemoryItems,
} from "@/lib/bot-helpers";
import { createThemedStyles, useMobileTheme } from "@/lib/theme";
import { BotTodaySections } from "./BotTodaySections";
import { GroupedRow as Row, GroupedSection as Section, useGroupedStyles } from "./grouped-list";

const ROUTINE_PREVIEW_LIMIT = 4;
const MEMORY_PREVIEW_LIMIT = 3;

/**
 * 助理的资料页。对话是助理模式的首页，其余东西都收在这里：
 * 近况、例行任务、记忆、分支话题，以及 Harness / 模型 / 人设等设置。
 */
export function BotProfilePage({
  bot,
  botCount,
  sessions,
  nowMs,
  modelLabel,
  onBack,
  onOpenTasks,
  onOpenTask,
  onAddTask,
  onToggleTask,
  onOpenMemory,
  onOpenThreads,
  onOpenHarness,
  onOpenModels,
  onOpenCapabilities,
  onOpenBots,
  onOpenNotice,
  onOpenThread,
  onCompleteReminder,
  onSnoozeReminder,
}: {
  bot: PublicBot;
  botCount: number;
  sessions: Record<string, SessionInfo>;
  nowMs: number;
  modelLabel: string;
  onBack: () => void;
  onOpenTasks: () => void;
  onOpenTask: (task: BotTask) => void;
  onAddTask: () => void;
  onToggleTask: (task: BotTask, enabled: boolean) => void;
  onOpenMemory: () => void;
  onOpenThreads: () => void;
  onOpenHarness: () => void;
  onOpenModels: () => void;
  onOpenCapabilities: () => void;
  onOpenBots: () => void;
  onOpenNotice: (notice: BotProactiveNotice) => void;
  onOpenThread: (thread: BotThread) => void;
  onCompleteReminder: (task: BotTask) => void;
  onSnoozeReminder: (task: BotTask) => void;
}) {
  const list = useGroupedStyles();
  const styles = useStyles();
  const { palette } = useMobileTheme();
  const routines = bot.tasks.filter((task) => task.kind !== "one_shot" && task.status !== "completed");
  const { active: memories } = splitMobileMemoryItems(bot.memoryItems);
  const sideThreads = bot.threads.filter((thread) => !thread.isPrimary).length;
  const harnessLabel = mobileBotHarnessLabel(bot);

  return (
    <ScrollView
      testID="bot-profile-page"
      contentContainerStyle={list.scroll}
      keyboardShouldPersistTaps="handled"
      showsVerticalScrollIndicator={false}
    >
      <Pressable
        accessibilityRole="button"
        accessibilityLabel="返回对话"
        hitSlop={8}
        onPress={onBack}
        style={({ pressed }) => [styles.back, pressed && list.pressed]}
      >
        <Icon name="chevron.left" size={17} color={palette.accent} weight="semibold" />
        <Text style={styles.backText}>对话</Text>
      </Pressable>

      <View style={styles.hero}>
        <View style={styles.avatar}>
          <Text style={styles.avatarEmoji}>{bot.avatar}</Text>
        </View>
        <Text style={styles.name}>{bot.name}</Text>
        {bot.description ? (
          <Text style={styles.description} numberOfLines={3}>
            {bot.description}
          </Text>
        ) : null}
      </View>

      <BotTodaySections
        bot={bot}
        sessions={sessions}
        nowMs={nowMs}
        onOpenTask={onOpenTask}
        onOpenNotice={onOpenNotice}
        onOpenThread={onOpenThread}
        onCompleteReminder={onCompleteReminder}
        onSnoozeReminder={onSnoozeReminder}
      />

      <Section
        title="例行任务"
        footer="也可以直接在对话里说「每天早上 8 点帮我…」，助理会自己建好。"
        styles={list}
      >
        {routines.slice(0, ROUTINE_PREVIEW_LIMIT).map((task, index) => (
          <Row
            key={task.id}
            first={index === 0}
            styles={list}
            accessibilityLabel={`例行任务：${task.name}`}
            onPress={() => onOpenTask(task)}
          >
            <Tile icon="clock.fill" />
            <View style={list.rowBody}>
              <Text style={list.rowTitle} numberOfLines={1}>
                {task.name}
              </Text>
              <Text style={list.rowSub} numberOfLines={1}>
                {formatMobileBotSchedule(task)}
                {task.status === "enabled" && task.nextRunAt
                  ? ` · ${formatMobileNextRunRelative(task.nextRunAt)}`
                  : ""}
              </Text>
            </View>
            <Switch
              accessibilityLabel={`${task.name} 是否启用`}
              value={task.status === "enabled"}
              onValueChange={(value) => onToggleTask(task, value)}
              trackColor={{ true: palette.success }}
            />
          </Row>
        ))}
        {routines.length > ROUTINE_PREVIEW_LIMIT || bot.tasks.length > routines.length ? (
          <Row first={routines.length === 0} styles={list} onPress={onOpenTasks}>
            <View style={list.rowBody}>
              <Text style={list.rowTitle}>全部任务与提醒</Text>
            </View>
            <Text style={list.rowValue}>{bot.tasks.length}</Text>
            <Chevron />
          </Row>
        ) : null}
        <Row first={bot.tasks.length === 0} styles={list} onPress={onAddTask}>
          <View style={list.rowBody}>
            <Text style={[list.rowTitle, { color: palette.accent }]}>添加任务</Text>
          </View>
        </Row>
      </Section>

      <Section
        title="记忆"
        footer="助理会在对话里自动记住重要的事。想改或想让它忘掉，直接跟它说，或者在这里编辑。"
        styles={list}
      >
        {memories.slice(0, MEMORY_PREVIEW_LIMIT).map((item, index) => (
          <Row key={item.id} first={index === 0} styles={list} onPress={onOpenMemory}>
            <View style={list.rowBody}>
              <Text style={list.rowTitle} numberOfLines={2}>
                {item.content}
              </Text>
              <Text style={list.rowSub}>{mobileMemoryCategoryLabel(item.category)}</Text>
            </View>
          </Row>
        ))}
        <Row first={memories.length === 0} styles={list} onPress={onOpenMemory}>
          <View style={list.rowBody}>
            <Text style={list.rowTitle}>{memories.length === 0 ? "还没有记忆" : "全部记忆"}</Text>
          </View>
          <Text style={list.rowValue}>{memories.length > 0 ? String(memories.length) : ""}</Text>
          <Chevron />
        </Row>
      </Section>

      <Section styles={list}>
        <Row first styles={list} onPress={onOpenThreads}>
          <Tile icon="arrow.triangle.branch" />
          <View style={list.rowBody}>
            <Text style={list.rowTitle}>分支话题</Text>
          </View>
          <Text style={list.rowValue}>{sideThreads > 0 ? String(sideThreads) : ""}</Text>
          <Chevron />
        </Row>
      </Section>

      <Section title="设置" styles={list}>
        <Row first styles={list} onPress={onOpenHarness}>
          <Tile icon="arrow.up.arrow.down" />
          <View style={list.rowBody}>
            <Text style={list.rowTitle}>Harness 与模型源</Text>
          </View>
          <Text style={list.rowValue} numberOfLines={1}>
            {harnessLabel}
          </Text>
          <Chevron />
        </Row>
        <Row first={false} styles={list} onPress={onOpenModels}>
          <Tile icon="command" />
          <View style={list.rowBody}>
            <Text style={list.rowTitle}>模型</Text>
          </View>
          <Text style={list.rowValue} numberOfLines={1}>
            {modelLabel}
          </Text>
          <Chevron />
        </Row>
        <Row first={false} styles={list} onPress={onOpenCapabilities}>
          <Tile icon="sparkles" />
          <View style={list.rowBody}>
            <Text style={list.rowTitle}>能力与人设</Text>
          </View>
          <Chevron />
        </Row>
        <Row first={false} styles={list} onPress={onOpenBots}>
          <Tile icon="square.stack.3d.up" />
          <View style={list.rowBody}>
            <Text style={list.rowTitle}>切换或新建 Bot</Text>
          </View>
          <Text style={list.rowValue}>{botCount > 1 ? String(botCount) : ""}</Text>
          <Chevron />
        </Row>
      </Section>
    </ScrollView>
  );

  function Tile({ icon }: { icon: IconName }) {
    return (
      <View style={list.iconTile}>
        <Icon name={icon} size={17} color={palette.accent} />
      </View>
    );
  }

  function Chevron() {
    return <Icon name="chevron.right" size={13} color={palette.textFaint} weight="semibold" />;
  }
}

const useStyles = createThemedStyles((palette) =>
  StyleSheet.create({
    back: { flexDirection: "row", alignItems: "center", gap: 3, alignSelf: "flex-start", paddingVertical: 4 },
    backText: { color: palette.accent, fontSize: 17 },
    hero: { alignItems: "center", gap: 6, paddingBottom: 4 },
    avatar: {
      width: 92,
      height: 92,
      borderRadius: 46,
      alignItems: "center",
      justifyContent: "center",
      backgroundColor: palette.surface,
    },
    avatarEmoji: { fontSize: 46 },
    name: { color: palette.text, fontSize: 28, fontWeight: "700", letterSpacing: 0.3, marginTop: 6 },
    description: {
      color: palette.textDim,
      fontSize: 15,
      lineHeight: 20,
      textAlign: "center",
      paddingHorizontal: 24,
    },
  }),
);
