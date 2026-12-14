import { useState } from "react";
import { ActivityIndicator, Alert, Pressable, ScrollView, Switch, Text, TextInput, View } from "react-native";
import type {
  AgentKind,
  BotAction,
  BotActionResult,
  ModelSource,
  PublicBot,
  S2CMessage,
} from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import { SheetAction } from "@/components/Sheet";
import { toast } from "@/components/Toast";
import {
  buildMobileBotCreateInput,
  buildMobileBotHarnessUpdateInput,
  buildMobileBotSourceUpdateInput,
  buildMobileBotUpdateInput,
  listMobileBotSourceOptions,
  MOBILE_AVATAR_PRESETS,
  MOBILE_BOT_AGENTS,
  MOBILE_ROLE_PRESETS,
  type MobileBotSourceOption,
} from "@/lib/bot-helpers";
import type { BotWorkbenchStyles } from "./styles";

type RuntimeAgentModel = Extract<S2CMessage, { type: "agent.models" }>["models"][number];

export type BotEditorSheetRoute =
  | { kind: "bots" }
  | { kind: "capabilities" }
  | { kind: "botEditor"; editingBotId: string | null }
  | { kind: "harness" }
  | { kind: "models" };

export function BotEditorSheet({
  bots,
  activeBot,
  route,
  modelLoading,
  modelOptions,
  activeModelId,
  activeEffort,
  accentColor,
  textFaintColor,
  styles,
  runAction,
  onSelectBot,
  onSelectSessionModel,
  onHarnessChanged,
  modelSources,
  modelSourcesLoading,
  modelSourcesError,
  onBindModelSource,
  onNavigate,
  onBackToMenu,
  onClose,
}: {
  bots: readonly PublicBot[];
  activeBot: PublicBot | undefined;
  route: BotEditorSheetRoute;
  modelLoading: boolean;
  modelOptions: readonly RuntimeAgentModel[];
  activeModelId: string | undefined;
  activeEffort: string | undefined;
  accentColor: string;
  textFaintColor: string;
  styles: BotWorkbenchStyles;
  runAction: (action: BotAction) => Promise<BotActionResult>;
  onSelectBot: (botId: string) => void;
  onSelectSessionModel: (model: RuntimeAgentModel, effort?: string) => Promise<void>;
  /** 切换成功后电脑端会换一条主对话，调用方据此丢掉旧的话题选择。 */
  onHarnessChanged?: (botId: string) => void;
  modelSources?: readonly ModelSource[];
  modelSourcesLoading?: boolean;
  modelSourcesError?: string | null;
  /** 让电脑端把这条模型源路由绑定成账号，返回绑定的账号 ID。 */
  onBindModelSource?: (option: MobileBotSourceOption) => Promise<string>;
  onNavigate: (next: BotEditorSheetRoute) => void;
  onBackToMenu: () => void;
  onClose: () => void;
}) {
  const [botName, setBotName] = useState("");
  const [botAvatar, setBotAvatar] = useState("🤖");
  const [botDesc, setBotDesc] = useState("");
  const [botPrompt, setBotPrompt] = useState("");
  const [botAgent, setBotAgent] = useState<AgentKind>("codex");
  const [botModel, setBotModel] = useState("");
  const [botCrossWs, setBotCrossWs] = useState(false);
  const [botSaving, setBotSaving] = useState(false);

  const editingId = route.kind === "botEditor" ? route.editingBotId : undefined;
  const editingTarget = editingId ? bots.find((b) => b.id === editingId) : undefined;
  const editorSyncKey =
    route.kind === "botEditor"
      ? editingId
        ? `${editingId}:${editingTarget?.updatedAt ?? ""}`
        : "__new__"
      : null;
  const [prevEditorSyncKey, setPrevEditorSyncKey] = useState<string | null>(null);
  if (prevEditorSyncKey !== editorSyncKey) {
    setPrevEditorSyncKey(editorSyncKey);
    if (route.kind === "botEditor") {
      if (editingId) {
        if (editingTarget) {
          setBotName(editingTarget.name);
          setBotAvatar(editingTarget.avatar);
          setBotDesc(editingTarget.description);
          setBotPrompt(editingTarget.systemPrompt);
          setBotAgent(editingTarget.agent);
          setBotModel(editingTarget.model ?? "");
          setBotCrossWs(editingTarget.allowCrossWorkspace);
        }
      } else {
        const preset = MOBILE_ROLE_PRESETS[0]!;
        setBotName("");
        setBotAvatar(preset.avatar);
        setBotDesc(preset.description);
        setBotPrompt(preset.systemPrompt);
        setBotAgent("codex");
        setBotModel("");
        setBotCrossWs(preset.allowCrossWorkspace);
      }
    }
  }

  const toggleCapability = async (
    key: "autoMemory" | "proactiveNotifications" | "allowCrossWorkspace",
    value: boolean,
  ) => {
    if (!activeBot || botSaving) return;
    setBotSaving(true);
    try {
      await runAction({
        kind: "update",
        botId: activeBot.id,
        input: buildMobileBotUpdateInput(activeBot, { [key]: value }),
      });
    } catch (err) {
      toast(err instanceof Error ? err.message : "更新设置失败");
    } finally {
      setBotSaving(false);
    }
  };

  const handleSaveBot = async (editingBotId: string | null) => {
    if (botSaving) return;
    if (!botName.trim()) {
      toast("请填写 Bot 名称");
      return;
    }
    setBotSaving(true);
    try {
      if (editingBotId) {
        const target = bots.find((b) => b.id === editingBotId);
        if (!target) throw new Error("未找到目标 Bot");
        await runAction({
          kind: "update",
          botId: target.id,
          input: buildMobileBotUpdateInput(target, {
            name: botName.trim(),
            avatar: botAvatar.trim() || "🤖",
            description: botDesc.trim(),
            systemPrompt: botPrompt.trim(),
            agent: botAgent,
            model: botModel.trim() || null,
            allowCrossWorkspace: botCrossWs,
          }),
        });
        toast("已保存 Bot 配置");
        onNavigate({ kind: "capabilities" });
      } else {
        const res = await runAction({
          kind: "create",
          input: buildMobileBotCreateInput({
            name: botName,
            avatar: botAvatar,
            description: botDesc,
            systemPrompt: botPrompt,
            agent: botAgent,
            model: botModel,
            allowCrossWorkspace: botCrossWs,
          }),
        });
        if (res.bot) onSelectBot(res.bot.id);
        toast(`已创建子 Bot「${botName.trim()}」`);
        onClose();
      }
    } catch (err) {
      toast(err instanceof Error ? err.message : "保存 Bot 失败");
    } finally {
      setBotSaving(false);
    }
  };

  const handleDeleteBot = (bot: PublicBot) => {
    if (bot.kind === "master" || botSaving) return;
    Alert.alert("删除子 Bot", `确定要删除「${bot.name}」吗？相关对话与记忆将被清理。`, [
      { text: "取消", style: "cancel" },
      {
        text: "删除",
        style: "destructive",
        onPress: () => {
          setBotSaving(true);
          void runAction({ kind: "delete", botId: bot.id })
            .then(() => {
              onSelectBot("master");
              onClose();
              toast(`已删除「${bot.name}」`);
            })
            .catch((e) => toast(e instanceof Error ? e.message : "删除失败"))
            .finally(() => setBotSaving(false));
        },
      },
    ]);
  };

  if (route.kind === "harness" && activeBot) {
    const sourceOptions = listMobileBotSourceOptions(modelSources ?? [], activeBot);
    const onSource = Boolean(activeBot.sourceBinding);
    const finish = (work: Promise<unknown>, done: string, failed: string) => {
      setBotSaving(true);
      void work
        .then(() => {
          onHarnessChanged?.(activeBot.id);
          toast(done);
          onClose();
        })
        .catch((err) => toast(err instanceof Error ? err.message : failed))
        .finally(() => setBotSaving(false));
    };
    return (
      <>
        <Pressable onPress={onBackToMenu} style={styles.backRow}>
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回菜单</Text>
        </Pressable>
        <Text style={styles.sheetSectionLabel}>Harness（订阅账号）</Text>
        {MOBILE_BOT_AGENTS.map((agent) => {
          const current = agent.id === activeBot.agent && !onSource;
          return (
            <SheetAction
              key={agent.id}
              label={`${current ? "✓ " : ""}${agent.label}`}
              detail={current ? "当前使用" : "用这个 Harness 的订阅账号和默认模型"}
              symbol="command"
              disabled={botSaving}
              onPress={() => {
                if (current) {
                  onClose();
                  return;
                }
                finish(
                  runAction({
                    kind: "update",
                    botId: activeBot.id,
                    // 模型、推理强度和模型源绑定都属于旧配置，切换时一并清空。
                    input: buildMobileBotHarnessUpdateInput(activeBot, agent.id),
                  }),
                  `已切换到 ${agent.label}`,
                  "切换 Harness 失败",
                );
              }}
            />
          );
        })}
        <Text style={styles.sheetSectionLabel}>API 模型源</Text>
        {modelSourcesLoading ? (
          <ActivityIndicator color={accentColor} style={{ marginVertical: 14 }} />
        ) : modelSourcesError ? (
          <Text style={styles.sheetHint}>{modelSourcesError}</Text>
        ) : sourceOptions.length === 0 ? (
          <Text style={styles.sheetHint}>
            电脑上还没有可用的模型源。在电脑端「账号与模型源」里添加并启用模型后，这里就能选。
          </Text>
        ) : (
          sourceOptions.map((option) => {
            const harness =
              MOBILE_BOT_AGENTS.find((item) => item.id === option.agent)?.label ?? option.agent;
            return (
              <SheetAction
                key={`${option.source.id}:${option.route.id}`}
                label={`${option.current ? "✓ " : ""}${option.source.name} · ${option.route.name}`}
                detail={option.current ? `当前使用 · 由 ${harness} 运行` : `${option.route.model} · 由 ${harness} 运行`}
                symbol="point.3.connected.trianglepath.dotted"
                disabled={botSaving || !onBindModelSource}
                onPress={() => {
                  if (option.current || !onBindModelSource) {
                    onClose();
                    return;
                  }
                  finish(
                    onBindModelSource(option).then((accountId) =>
                      runAction({
                        kind: "update",
                        botId: activeBot.id,
                        input: buildMobileBotSourceUpdateInput(activeBot, option, accountId),
                      }),
                    ),
                    `已切换到 ${option.source.name} · ${option.route.name}`,
                    "切换模型源失败",
                  );
                }}
              />
            );
          })
        )}
        <Text style={styles.sheetHint}>
          切换后会开一条新的主对话，记忆与任务保留；旧对话留在分支话题里。
        </Text>
      </>
    );
  }

  if (route.kind === "bots") {
    return (
      <>
        <SheetAction
          label="新建专职子 Bot"
          detail="设定角色人设与专属引擎"
          symbol="plus"
          onPress={() => onNavigate({ kind: "botEditor", editingBotId: null })}
        />
        {bots.map((b) => (
          <SheetAction
            key={b.id}
            label={`${b.id === activeBot?.id ? "✓ " : ""}${b.avatar} ${b.name}`}
            detail={`${b.kind === "master" ? "主控" : "子 Bot"} · ${b.agent}${b.unreadProactiveCount > 0 ? ` · ${b.unreadProactiveCount} 条提醒` : ""}`}
            symbol="bubble.left.and.text.bubble.right"
            onPress={() => {
              onSelectBot(b.id);
              onClose();
            }}
          />
        ))}
      </>
    );
  }

  if (route.kind === "capabilities" && activeBot) {
    return (
      <View style={styles.sheetStack}>
        <Pressable onPress={onBackToMenu} style={styles.backRow}>
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回菜单</Text>
        </Pressable>
        <View style={styles.card}>
          <View style={styles.cardHead}>
            <Text style={{ fontSize: 28 }}>{activeBot.avatar}</Text>
            <View style={{ flex: 1 }}>
              <Text style={styles.cardTitle}>{activeBot.name}</Text>
              <Text style={styles.cardMeta}>
                {activeBot.agent}
                {activeBot.model ? ` · ${activeBot.model}` : ""}
              </Text>
            </View>
            <Pressable
              onPress={() => onNavigate({ kind: "botEditor", editingBotId: activeBot.id })}
              style={styles.ghostBtn}
            >
              <Text style={styles.ghostBtnText}>编辑</Text>
            </Pressable>
          </View>
          {Boolean(activeBot.description) && (
            <Text style={styles.cardBody}>{activeBot.description}</Text>
          )}
        </View>

        <View style={styles.card}>
          <View style={[styles.switchRow, { borderTopWidth: 0, paddingTop: 0 }]}>
            <View style={{ flex: 1 }}>
              <Text style={styles.switchLabel}>主动长期记忆</Text>
              <Text style={styles.cardMeta}>对话自动带入长期记忆卡片</Text>
            </View>
            <Switch
              value={activeBot.autoMemory}
              disabled={botSaving}
              onValueChange={(v) => void toggleCapability("autoMemory", v)}
            />
          </View>
          <View style={styles.switchRow}>
            <View style={{ flex: 1 }}>
              <Text style={styles.switchLabel}>后台主动提醒</Text>
              <Text style={styles.cardMeta}>定时任务完成时标红提醒</Text>
            </View>
            <Switch
              value={activeBot.proactiveNotifications}
              disabled={botSaving}
              onValueChange={(v) => void toggleCapability("proactiveNotifications", v)}
            />
          </View>
          <View style={styles.switchRow}>
            <View style={{ flex: 1 }}>
              <Text style={styles.switchLabel}>多 Bot 协同</Text>
              <Text style={styles.cardMeta}>允许派发任务给专职子 Bot</Text>
            </View>
            <Switch
              value={activeBot.allowCrossWorkspace}
              disabled={botSaving}
              onValueChange={(v) => void toggleCapability("allowCrossWorkspace", v)}
            />
          </View>
        </View>

        <View style={styles.card}>
          <View style={styles.cardHead}>
            <Text style={styles.switchLabel}>飞书外挂</Text>
            <Text style={styles.badgeText}>
              {activeBot.feishu.enabled ? "已开启" : "未开启"}
            </Text>
          </View>
          {activeBot.feishu.enabled ? (
            <Pressable
              onPress={() =>
                void runAction({ kind: "feishu.reconnect", botId: activeBot.id })
                  .then(() => toast("已触发飞书重连"))
                  .catch((e) => toast(e instanceof Error ? e.message : "重连失败"))
              }
              style={styles.ghostBtn}
            >
              <Text style={styles.ghostBtnText}>重连飞书长连接</Text>
            </Pressable>
          ) : (
            <Text style={styles.cardMeta}>仅作为可选外挂渠道，可在桌面端配置密钥。</Text>
          )}
        </View>

        {activeBot.kind !== "master" && (
          <Pressable onPress={() => handleDeleteBot(activeBot)} style={styles.dangerBtn}>
            <Text style={styles.dangerBtnText}>删除子 Bot</Text>
          </Pressable>
        )}
      </View>
    );
  }

  if (route.kind === "botEditor") {
    return (
      <View style={styles.sheetStack}>
        <Pressable
          onPress={() =>
            onNavigate(route.editingBotId ? { kind: "capabilities" } : { kind: "bots" })
          }
          style={styles.backRow}
        >
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回</Text>
        </Pressable>
        {!route.editingBotId && (
          <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
            {MOBILE_ROLE_PRESETS.map((preset) => (
              <Pressable
                key={preset.id}
                onPress={() => {
                  if (!botName.trim()) setBotName(preset.label);
                  setBotAvatar(preset.avatar);
                  setBotDesc(preset.description);
                  setBotPrompt(preset.systemPrompt);
                  setBotCrossWs(preset.allowCrossWorkspace);
                }}
                style={styles.presetChip}
              >
                <Text style={styles.presetChipText}>
                  {preset.avatar} {preset.label}
                </Text>
              </Pressable>
            ))}
          </ScrollView>
        )}
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
          {MOBILE_AVATAR_PRESETS.map((av) => (
            <Pressable
              key={av}
              onPress={() => setBotAvatar(av)}
              style={[styles.filterChip, botAvatar === av && styles.filterChipActive]}
            >
              <Text style={{ fontSize: 16 }}>{av}</Text>
            </Pressable>
          ))}
        </ScrollView>
        <TextInput
          style={styles.inlineInput}
          value={botName}
          onChangeText={setBotName}
          placeholder="Bot 名称，例如：深度调研助理"
          placeholderTextColor={textFaintColor}
        />
        <TextInput
          style={styles.inlineInput}
          value={botDesc}
          onChangeText={setBotDesc}
          placeholder="一句话定位说明（可选）"
          placeholderTextColor={textFaintColor}
        />
        <TextInput
          style={[styles.inlineInput, { minHeight: 84, textAlignVertical: "top" }]}
          value={botPrompt}
          onChangeText={setBotPrompt}
          placeholder="人设与系统提示词…"
          placeholderTextColor={textFaintColor}
          multiline
        />
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
          {MOBILE_BOT_AGENTS.map((a) => (
            <Pressable
              key={a.id}
              onPress={() => setBotAgent(a.id)}
              style={[styles.filterChip, botAgent === a.id && styles.filterChipActive]}
            >
              <Text style={[styles.filterChipText, botAgent === a.id && styles.filterChipTextActive]}>
                {a.label}
              </Text>
            </Pressable>
          ))}
        </ScrollView>
        <TextInput
          style={styles.inlineInput}
          value={botModel}
          onChangeText={setBotModel}
          placeholder="默认模型 ID（留空使用引擎默认）"
          placeholderTextColor={textFaintColor}
          autoCapitalize="none"
        />
        <View style={styles.switchRow}>
          <Text style={styles.switchLabel}>允许跨工作区 / 团队协同</Text>
          <Switch value={botCrossWs} onValueChange={setBotCrossWs} />
        </View>
        <Pressable
          disabled={botSaving}
          onPress={() => void handleSaveBot(route.editingBotId)}
          style={styles.primaryBtn}
        >
          <Text style={styles.primaryBtnText}>
            {botSaving ? "保存中…" : route.editingBotId ? "保存配置" : "创建 Bot"}
          </Text>
        </Pressable>
      </View>
    );
  }

  return (
    <View style={styles.sheetStack}>
      <Pressable onPress={onBackToMenu} style={styles.backRow}>
        <Icon name="chevron.left" size={14} color={accentColor} />
        <Text style={styles.backRowText}>返回菜单</Text>
      </Pressable>
      {modelLoading ? (
        <ActivityIndicator color={accentColor} style={{ marginVertical: 24 }} />
      ) : modelOptions.length === 0 ? (
        <View style={styles.emptyCard}>
          <Text style={styles.emptySub}>当前会话未返回可选模型列表，将沿用 Bot 默认引擎配置。</Text>
        </View>
      ) : (
        modelOptions.map((m) => {
          const isSelected = m.id === activeModelId || (!activeModelId && m.isDefault);
          return (
            <View key={m.id} style={styles.card}>
              <SheetAction
                label={`${isSelected ? "✓ " : ""}${m.label}`}
                detail={m.description || m.id}
                symbol="command"
                onPress={() => void onSelectSessionModel(m, m.defaultEffort)}
              />
              {m.supportedEfforts.length > 0 && (
                <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
                  {m.supportedEfforts.map((eff) => {
                    const effActive = isSelected && activeEffort === eff;
                    return (
                      <Pressable
                        key={eff}
                        onPress={() => void onSelectSessionModel(m, eff)}
                        style={[styles.filterChip, effActive && styles.filterChipActive]}
                      >
                        <Text style={[styles.filterChipText, effActive && styles.filterChipTextActive]}>
                          {eff}
                        </Text>
                      </Pressable>
                    );
                  })}
                </ScrollView>
              )}
            </View>
          );
        })
      )}
    </View>
  );
}
