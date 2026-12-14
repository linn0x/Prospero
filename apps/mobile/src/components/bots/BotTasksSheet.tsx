import { useState } from "react";
import { Alert, Pressable, ScrollView, Switch, Text, TextInput, View } from "react-native";
import type {
  BotAction,
  BotActionResult,
  BotTask,
  BotTaskDelivery,
  BotTaskKind,
  PublicBot,
} from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import { SheetAction } from "@/components/Sheet";
import { toast } from "@/components/Toast";
import {
  formatMobileBotSchedule,
  formatMobileNextRunRelative,
  MOBILE_ONESHOT_DELAYS,
  MOBILE_SCHEDULE_PRESETS,
  type MobileOneShotDelayId,
  resolveOneShotTaskRunAt,
} from "@/lib/bot-helpers";
import type { BotWorkbenchStyles } from "./styles";

export const MOBILE_TASK_PRESETS: readonly {
  id: string;
  title: string;
  prompt: string;
  kind: BotTaskKind;
  rrule?: string;
  offsetMs?: number;
}[] = [
  {
    id: "morning",
    title: "每日早报 08:00",
    prompt: "结合我的长期记忆和近期项目，生成今日核心待办与重点提示简报。",
    kind: "cron",
    rrule: "FREQ=DAILY;BYHOUR=8;BYMINUTE=0",
  },
  {
    id: "heartbeat",
    title: "每小时巡检",
    prompt: "检查当前是否有需要跟进或预警的事项，如有重要发现主动向我汇报。",
    kind: "heartbeat",
    rrule: "FREQ=HOURLY;INTERVAL=1",
  },
  {
    id: "one-hour",
    title: "1 小时后提醒我",
    prompt: "到了约定的时间，请主动提醒我确认当前推进事项的进展。",
    kind: "one_shot",
    offsetMs: 3_600_000,
  },
];

export type TaskSheetRoute =
  | { kind: "tasks" }
  | { kind: "taskAction"; taskId: string }
  | { kind: "taskEditor"; editingTaskId: string | null };

function computePresetRunAt(offsetMs: number): number {
  return Date.now() + offsetMs;
}

export function BotTasksSheet({
  bot,
  route,
  accentColor,
  textFaintColor,
  styles,
  runAction,
  onNavigate,
  onBackToMenu,
  menuBackLabel = "返回菜单",
  onClose,
}: {
  bot: PublicBot;
  route: TaskSheetRoute;
  accentColor: string;
  textFaintColor: string;
  styles: BotWorkbenchStyles;
  runAction: (action: BotAction) => Promise<BotActionResult>;
  onNavigate: (next: TaskSheetRoute) => void;
  onBackToMenu: () => void;
  /** 作为独立页面内嵌在资料页下时，返回入口的文案。 */
  menuBackLabel?: string;
  onClose: () => void;
}) {
  const [taskName, setTaskName] = useState("");
  const [taskPrompt, setTaskPrompt] = useState("");
  const [taskKind, setTaskKind] = useState<BotTaskKind>("cron");
  const [taskRrule, setTaskRrule] = useState("FREQ=DAILY;BYHOUR=8;BYMINUTE=0");
  const [taskOneShotPreset, setTaskOneShotPreset] = useState<MobileOneShotDelayId>("1h");
  const [taskOneShotTouched, setTaskOneShotTouched] = useState(false);
  const [taskDelivery, setTaskDelivery] = useState<BotTaskDelivery>("primary_thread");
  const [taskNotifyApp, setTaskNotifyApp] = useState(true);
  const [taskFeishuChatId, setTaskFeishuChatId] = useState("");
  const [busy, setBusy] = useState(false);

  const openTaskEditor = (existing?: BotTask) => {
    if (existing) {
      setTaskName(existing.name);
      setTaskPrompt(existing.prompt);
      setTaskKind(existing.kind);
      setTaskRrule(existing.rrule ?? "FREQ=DAILY;BYHOUR=8;BYMINUTE=0");
      setTaskOneShotPreset("1h");
      setTaskOneShotTouched(false);
      setTaskDelivery(existing.delivery);
      setTaskNotifyApp(existing.notifyApp);
      setTaskFeishuChatId(existing.notifyFeishuChatId ?? "");
      onNavigate({ kind: "taskEditor", editingTaskId: existing.id });
    } else {
      setTaskName("");
      setTaskPrompt("");
      setTaskKind("cron");
      setTaskRrule("FREQ=DAILY;BYHOUR=8;BYMINUTE=0");
      setTaskOneShotPreset("1h");
      setTaskOneShotTouched(true);
      setTaskDelivery("primary_thread");
      setTaskNotifyApp(true);
      setTaskFeishuChatId("");
      onNavigate({ kind: "taskEditor", editingTaskId: null });
    }
  };

  const handleSaveTask = async (
    preset?: (typeof MOBILE_TASK_PRESETS)[number],
    editingTaskId?: string | null,
  ) => {
    if (busy) return;
    const name = preset ? preset.title : taskName.trim();
    const prompt = preset ? preset.prompt : taskPrompt.trim();
    const kind = preset ? preset.kind : taskKind;
    const rrule = preset ? preset.rrule : taskRrule.trim();
    if (!name || !prompt) {
      toast("请填写任务名称和执行指令");
      return;
    }
    const existingTask = editingTaskId
      ? bot.tasks.find((t) => t.id === editingTaskId)
      : undefined;
    const runAt =
      kind === "one_shot"
        ? preset?.offsetMs
          ? computePresetRunAt(preset.offsetMs)
          : resolveOneShotTaskRunAt(existingTask, taskOneShotPreset, taskOneShotTouched)
        : null;
    const notifyFeishuChatId = taskFeishuChatId.trim() || null;

    setBusy(true);
    try {
      if (editingTaskId) {
        await runAction({
          kind: "task.update",
          botId: bot.id,
          taskId: editingTaskId,
          input: {
            name,
            prompt,
            kind,
            rrule: kind === "one_shot" ? null : rrule || "FREQ=DAILY;BYHOUR=8;BYMINUTE=0",
            runAt,
            delivery: taskDelivery,
            notifyApp: taskNotifyApp,
            notifyFeishuChatId,
            status: null,
          },
        });
        toast("已更新后台任务");
      } else {
        await runAction({
          kind: "task.create",
          botId: bot.id,
          input: {
            name,
            prompt,
            kind,
            rrule: kind === "one_shot" ? null : rrule || "FREQ=DAILY;BYHOUR=8;BYMINUTE=0",
            runAt,
            delivery: taskDelivery,
            notifyApp: taskNotifyApp,
            notifyFeishuChatId,
          },
        });
        toast(`已创建后台任务「${name}」`);
      }
      setTaskName("");
      setTaskPrompt("");
      onNavigate({ kind: "tasks" });
    } catch (err) {
      toast(err instanceof Error ? err.message : "保存任务失败");
    } finally {
      setBusy(false);
    }
  };

  if (route.kind === "tasks") {
    return (
      <View style={styles.sheetStack}>
        <View style={styles.sheetNavRow}>
          <Pressable onPress={onBackToMenu} style={styles.backRow}>
            <Icon name="chevron.left" size={14} color={accentColor} />
            <Text style={styles.backRowText}>{menuBackLabel}</Text>
          </Pressable>
          <Pressable onPress={() => openTaskEditor()} style={styles.primaryBtn}>
            <Text style={styles.primaryBtnText}>+ 新建任务</Text>
          </Pressable>
        </View>

        {bot.tasks.length === 0 ? (
          <View style={styles.emptyCard}>
            <Text style={styles.emptyTitle}>暂无后台任务</Text>
            <Text style={styles.emptySub}>可直接选用模板，或在对话里用自然语言定时。</Text>
            <View style={styles.presetGrid}>
              {MOBILE_TASK_PRESETS.map((preset) => (
                <Pressable
                  key={preset.id}
                  disabled={busy}
                  onPress={() => void handleSaveTask(preset)}
                  style={({ pressed }) => [styles.presetChip, pressed && styles.pressed]}
                >
                  <Text style={styles.presetChipText}>{preset.title}</Text>
                </Pressable>
              ))}
            </View>
          </View>
        ) : (
          bot.tasks.map((task) => (
            <Pressable
              key={task.id}
              onPress={() => onNavigate({ kind: "taskAction", taskId: task.id })}
              style={({ pressed }) => [styles.card, pressed && styles.pressed]}
            >
              <View style={styles.cardHead}>
                <Text style={styles.cardTitle} numberOfLines={1}>
                  {task.name}
                </Text>
                <Text style={styles.badgeText}>
                  {task.status === "enabled"
                    ? "运行中"
                    : task.status === "paused"
                      ? "已暂停"
                      : "已完成"}
                </Text>
              </View>
              <Text style={styles.cardMeta} numberOfLines={1}>
                {formatMobileBotSchedule(task)}
                {task.status === "enabled" && task.nextRunAt
                  ? ` · 下次: ${formatMobileNextRunRelative(task.nextRunAt)}`
                  : ""}
              </Text>
              {task.lastError ? (
                <Text style={styles.errorText} numberOfLines={2}>
                  上次异常：{task.lastError}
                </Text>
              ) : task.lastSummary ? (
                <Text style={styles.summaryText} numberOfLines={2}>
                  {task.lastSummary}
                </Text>
              ) : null}
            </Pressable>
          ))
        )}
      </View>
    );
  }

  if (route.kind === "taskAction") {
    const liveTask = bot.tasks.find((t) => t.id === route.taskId);
    if (!liveTask) {
      return (
        <View style={styles.sheetStack}>
          <Pressable onPress={() => onNavigate({ kind: "tasks" })} style={styles.backRow}>
            <Icon name="chevron.left" size={14} color={accentColor} />
            <Text style={styles.backRowText}>返回任务列表</Text>
          </Pressable>
          <View style={styles.emptyCard}>
            <Text style={styles.emptySub}>该任务已不存在或已在其他端移除。</Text>
          </View>
        </View>
      );
    }

    return (
      <>
        <Pressable onPress={() => onNavigate({ kind: "tasks" })} style={styles.backRow}>
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回任务列表</Text>
        </Pressable>
        <SheetAction
          label="立即运行"
          detail="马上触发一次并推送结果"
          symbol="play.fill"
          onPress={() => {
            if (busy) return;
            setBusy(true);
            onClose();
            void runAction({ kind: "task.run", botId: bot.id, taskId: liveTask.id })
              .then(() => toast("已触发执行"))
              .catch((e) => toast(e instanceof Error ? e.message : "运行失败"))
              .finally(() => setBusy(false));
          }}
        />
        <SheetAction
          label="编辑任务"
          detail={formatMobileBotSchedule(liveTask)}
          symbol="pencil"
          onPress={() => openTaskEditor(liveTask)}
        />
        {liveTask.status !== "completed" && (
          <SheetAction
            label={liveTask.status === "enabled" ? "暂停任务" : "恢复任务"}
            detail={liveTask.status === "enabled" ? "暂停自动调度" : "恢复自动调度"}
            symbol="clock.fill"
            onPress={() => {
              if (busy) return;
              setBusy(true);
              void runAction({
                kind: liveTask.status === "enabled" ? "task.pause" : "task.resume",
                botId: bot.id,
                taskId: liveTask.id,
              })
                .then(() => onNavigate({ kind: "tasks" }))
                .catch((e) => toast(e instanceof Error ? e.message : "操作失败"))
                .finally(() => setBusy(false));
            }}
          />
        )}
        <SheetAction
          label="删除任务"
          destructive
          symbol="trash"
          onPress={() => {
            Alert.alert("删除任务", `确定删除「${liveTask.name}」吗？`, [
              { text: "取消", style: "cancel" },
              {
                text: "删除",
                style: "destructive",
                onPress: () => {
                  if (busy) return;
                  setBusy(true);
                  void runAction({
                    kind: "task.delete",
                    botId: bot.id,
                    taskId: liveTask.id,
                  })
                    .then(() => onNavigate({ kind: "tasks" }))
                    .catch((e) => toast(e instanceof Error ? e.message : "删除失败"))
                    .finally(() => setBusy(false));
                },
              },
            ]);
          }}
        />
      </>
    );
  }

  return (
    <View style={styles.sheetStack}>
      <Pressable onPress={() => onNavigate({ kind: "tasks" })} style={styles.backRow}>
        <Icon name="chevron.left" size={14} color={accentColor} />
        <Text style={styles.backRowText}>返回任务列表</Text>
      </Pressable>
      {!route.editingTaskId && (
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
          {MOBILE_TASK_PRESETS.map((preset) => (
            <Pressable
              key={preset.id}
              onPress={() => {
                setTaskName(preset.title);
                setTaskPrompt(preset.prompt);
                setTaskKind(preset.kind);
                if (preset.rrule) setTaskRrule(preset.rrule);
              }}
              style={styles.presetChip}
            >
              <Text style={styles.presetChipText}>{preset.title}</Text>
            </Pressable>
          ))}
        </ScrollView>
      )}
      <TextInput
        style={styles.inlineInput}
        value={taskName}
        onChangeText={setTaskName}
        placeholder="任务名称，例如：每日早报"
        placeholderTextColor={textFaintColor}
      />
      <TextInput
        style={[styles.inlineInput, { minHeight: 72, textAlignVertical: "top" }]}
        value={taskPrompt}
        onChangeText={setTaskPrompt}
        placeholder="指令内容：到点后让 Bot 做什么…"
        placeholderTextColor={textFaintColor}
        multiline
      />
      <View style={styles.chipRow}>
        {(
          [
            ["cron", "定时周期"],
            ["heartbeat", "心跳巡检"],
            ["one_shot", "一次性提醒"],
          ] as const
        ).map(([k, label]) => (
          <Pressable
            key={k}
            onPress={() => setTaskKind(k)}
            style={[styles.filterChip, taskKind === k && styles.filterChipActive]}
          >
            <Text style={[styles.filterChipText, taskKind === k && styles.filterChipTextActive]}>
              {label}
            </Text>
          </Pressable>
        ))}
      </View>
      {taskKind === "one_shot" ? (
        <View style={{ gap: 6 }}>
          {route.editingTaskId && !taskOneShotTouched && (
            <Text style={styles.cardMeta}>
              保持原定提醒时间（点击下方选项可重新设定相对时间）：
              {formatMobileBotSchedule({
                kind: "one_shot",
                rrule: null,
                runAt: bot.tasks.find((t) => t.id === route.editingTaskId)?.runAt ?? null,
              })}
            </Text>
          )}
          <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
            {MOBILE_ONESHOT_DELAYS.map((opt) => {
              const active = (taskOneShotTouched || !route.editingTaskId) && taskOneShotPreset === opt.id;
              return (
                <Pressable
                  key={opt.id}
                  onPress={() => {
                    setTaskOneShotPreset(opt.id);
                    setTaskOneShotTouched(true);
                  }}
                  style={[styles.filterChip, active && styles.filterChipActive]}
                >
                  <Text style={[styles.filterChipText, active && styles.filterChipTextActive]}>
                    {opt.label}
                  </Text>
                </Pressable>
              );
            })}
          </ScrollView>
        </View>
      ) : (
        <View style={{ gap: 8 }}>
          <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
            {MOBILE_SCHEDULE_PRESETS.map((p) => (
              <Pressable
                key={p.id}
                onPress={() => setTaskRrule(p.rrule)}
                style={[styles.filterChip, taskRrule === p.rrule && styles.filterChipActive]}
              >
                <Text
                  style={[
                    styles.filterChipText,
                    taskRrule === p.rrule && styles.filterChipTextActive,
                  ]}
                >
                  {p.label}
                </Text>
              </Pressable>
            ))}
          </ScrollView>
          <TextInput
            style={styles.inlineInput}
            value={taskRrule}
            onChangeText={setTaskRrule}
            placeholder="FREQ=DAILY;BYHOUR=8;BYMINUTE=0"
            placeholderTextColor={textFaintColor}
          />
        </View>
      )}
      <View style={styles.chipRow}>
        {(
          [
            ["primary_thread", "结果写入主对话"],
            ["new_side_chat", "新建分支话题"],
          ] as const
        ).map(([d, label]) => (
          <Pressable
            key={d}
            onPress={() => setTaskDelivery(d)}
            style={[styles.filterChip, taskDelivery === d && styles.filterChipActive]}
          >
            <Text style={[styles.filterChipText, taskDelivery === d && styles.filterChipTextActive]}>
              {label}
            </Text>
          </Pressable>
        ))}
      </View>
      <View style={styles.switchRow}>
        <Text style={styles.switchLabel}>完成后在 App 红点提醒</Text>
        <Switch value={taskNotifyApp} onValueChange={setTaskNotifyApp} />
      </View>
      {bot.feishu.enabled && (
        <TextInput
          style={styles.inlineInput}
          value={taskFeishuChatId}
          onChangeText={setTaskFeishuChatId}
          placeholder="可选：同步推送到飞书群聊 ID"
          placeholderTextColor={textFaintColor}
        />
      )}
      <Pressable
        disabled={busy}
        onPress={() => void handleSaveTask(undefined, route.editingTaskId)}
        style={styles.primaryBtn}
      >
        <Text style={styles.primaryBtnText}>
          {busy ? "保存中…" : route.editingTaskId ? "保存修改" : "确认创建"}
        </Text>
      </Pressable>
    </View>
  );
}
