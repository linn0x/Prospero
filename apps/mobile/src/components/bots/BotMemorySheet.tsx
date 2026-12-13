import { useMemo, useRef, useState } from "react";
import { ActivityIndicator, Alert, Pressable, ScrollView, Text, TextInput, View } from "react-native";
import type {
  BotAction,
  BotActionResult,
  BotMemoryCategory,
  BotMemoryEntry,
  PublicBot,
} from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import { SheetAction } from "@/components/Sheet";
import { toast } from "@/components/Toast";
import {
  filterMobileMemoryItems,
  MOBILE_MEMORY_CATEGORIES,
  mobileMemoryCategoryLabel,
  splitMobileMemoryItems,
} from "@/lib/bot-helpers";
import type { BotWorkbenchStyles } from "./styles";

export type MemorySheetRoute =
  | { kind: "memory" }
  | { kind: "memoryAdd" }
  | { kind: "memoryAction"; itemId: string }
  | { kind: "memoryEdit"; itemId: string }
  | { kind: "memoryMarkdown" };

export function BotMemorySheet({
  bot,
  route,
  accentColor,
  textFaintColor,
  dangerColor,
  styles,
  runAction,
  onNavigate,
  onBackToMenu,
  menuBackLabel = "返回菜单",
}: {
  bot: PublicBot;
  route: MemorySheetRoute;
  accentColor: string;
  textFaintColor: string;
  dangerColor: string;
  styles: BotWorkbenchStyles;
  runAction: (action: BotAction) => Promise<BotActionResult>;
  onNavigate: (next: MemorySheetRoute) => void;
  onBackToMenu: () => void;
  /** 作为独立页面内嵌在资料页下时，返回入口的文案。 */
  menuBackLabel?: string;
}) {
  const [memCategory, setMemCategory] = useState<BotMemoryCategory>("preference");
  const [memFilter, setMemFilter] = useState<"all" | BotMemoryCategory>("all");
  const [memQuery, setMemQuery] = useState("");
  const [memContent, setMemContent] = useState("");
  const [memBusy, setMemBusy] = useState(false);
  const [actionBusy, setActionBusy] = useState(false);

  const [editMemCategory, setEditMemCategory] = useState<BotMemoryCategory>("preference");
  const [editMemContent, setEditMemContent] = useState("");
  const [editMemBusy, setEditMemBusy] = useState(false);

  const [mdEntries, setMdEntries] = useState<BotMemoryEntry[]>([]);
  const [mdSelectedKey, setMdSelectedKey] = useState<string>("global");
  const [mdContent, setMdContent] = useState("");
  const [mdLoadedContent, setMdLoadedContent] = useState("");
  const [mdLoading, setMdLoading] = useState(false);
  const [mdSaving, setMdSaving] = useState(false);
  const mdReqSeqRef = useRef(0);

  const mdDirty = mdContent !== mdLoadedContent;

  const { active: activeMemories, archived: archivedMemories } = useMemo(
    () => splitMobileMemoryItems(bot.memoryItems),
    [bot.memoryItems],
  );
  const filteredMemories = useMemo(
    () => filterMobileMemoryItems(activeMemories, memFilter, memQuery),
    [activeMemories, memFilter, memQuery],
  );

  const confirmDiscardMd = (onProceed: () => void) => {
    if (!mdDirty) {
      onProceed();
      return;
    }
    Alert.alert("放弃未保存修改", "当前记忆文档有未保存修改，确定放弃吗？", [
      { text: "继续编辑", style: "cancel" },
      { text: "放弃", style: "destructive", onPress: onProceed },
    ]);
  };

  const loadMarkdownEntry = async (botId: string, key: string) => {
    const seq = ++mdReqSeqRef.current;
    setMdSelectedKey(key);
    setMdLoading(true);
    try {
      const res = await runAction({ kind: "memory.entry.read", botId, key });
      if (seq !== mdReqSeqRef.current) return;
      const content = res.memory?.content ?? "";
      setMdContent(content);
      setMdLoadedContent(content);
    } catch (err) {
      if (seq === mdReqSeqRef.current) {
        toast(err instanceof Error ? err.message : "读取记忆文档失败");
      }
    } finally {
      if (seq === mdReqSeqRef.current) {
        setMdLoading(false);
      }
    }
  };

  const openMarkdownMemory = async () => {
    onNavigate({ kind: "memoryMarkdown" });
    const seq = ++mdReqSeqRef.current;
    setMdLoading(true);
    try {
      const listRes = await runAction({ kind: "memory.list", botId: bot.id });
      if (seq !== mdReqSeqRef.current) return;
      const entries = listRes.memories ?? [];
      setMdEntries(entries);
      const firstKey =
        entries.find((e) => e.key === "global")?.key ?? entries[0]?.key ?? "global";
      setMdSelectedKey(firstKey);
      const readRes = await runAction({
        kind: "memory.entry.read",
        botId: bot.id,
        key: firstKey,
      });
      if (seq !== mdReqSeqRef.current) return;
      const content = readRes.memory?.content ?? "";
      setMdContent(content);
      setMdLoadedContent(content);
    } catch (err) {
      if (seq === mdReqSeqRef.current) {
        toast(err instanceof Error ? err.message : "加载记忆文档失败");
      }
    } finally {
      if (seq === mdReqSeqRef.current) {
        setMdLoading(false);
      }
    }
  };

  const handleAddMemory = async () => {
    if (!memContent.trim() || memBusy) return;
    setMemBusy(true);
    try {
      await runAction({
        kind: "memory.item.add",
        botId: bot.id,
        category: memCategory,
        content: memContent.trim(),
        scope: "global",
        pinned: false,
        source: "manual",
      });
      setMemContent("");
      onNavigate({ kind: "memory" });
      toast("已记住");
    } catch (err) {
      toast(err instanceof Error ? err.message : "保存记忆失败");
    } finally {
      setMemBusy(false);
    }
  };

  const handleSaveMemoryEdit = async (itemId: string) => {
    if (editMemBusy || !editMemContent.trim()) return;
    setEditMemBusy(true);
    try {
      await runAction({
        kind: "memory.item.update",
        botId: bot.id,
        itemId,
        category: editMemCategory,
        content: editMemContent.trim(),
        pinned: null,
      });
      onNavigate({ kind: "memory" });
      toast("已更新记忆");
    } catch (err) {
      toast(err instanceof Error ? err.message : "更新记忆失败");
    } finally {
      setEditMemBusy(false);
    }
  };

  const handleSaveMarkdownEntry = async () => {
    if (mdSaving) return;
    setMdSaving(true);
    try {
      const entry = mdEntries.find((e) => e.key === mdSelectedKey);
      await runAction({
        kind: "memory.entry.write",
        botId: bot.id,
        key: mdSelectedKey,
        content: mdContent,
        label: entry?.label ?? null,
        chatId: entry?.chatId ?? null,
        chatName: entry?.chatName ?? null,
        userId: entry?.userId ?? null,
        userName: entry?.userName ?? null,
      });
      setMdLoadedContent(mdContent);
      const listRes = await runAction({ kind: "memory.list", botId: bot.id });
      if (listRes.memories) setMdEntries(listRes.memories);
      toast("已保存 Markdown 记忆");
    } catch (err) {
      toast(err instanceof Error ? err.message : "保存失败");
    } finally {
      setMdSaving(false);
    }
  };

  const handleDeleteMarkdownEntry = () => {
    if (mdSelectedKey === "global") return;
    Alert.alert("删除作用域文档", "确定清空并删除该作用域的 Markdown 记忆吗？", [
      { text: "取消", style: "cancel" },
      {
        text: "删除",
        style: "destructive",
        onPress: () => {
          void runAction({
            kind: "memory.entry.delete",
            botId: bot.id,
            key: mdSelectedKey,
          })
            .then(async () => {
              const listRes = await runAction({ kind: "memory.list", botId: bot.id });
              const entries = listRes.memories ?? [];
              setMdEntries(entries);
              await loadMarkdownEntry(bot.id, "global");
              toast("已删除该记忆文档");
            })
            .catch((e) => toast(e instanceof Error ? e.message : "删除失败"));
        },
      },
    ]);
  };

  if (route.kind === "memory") {
    return (
      <View style={styles.sheetStack}>
        <View style={styles.sheetNavRow}>
          <Pressable onPress={onBackToMenu} style={styles.backRow}>
            <Icon name="chevron.left" size={14} color={accentColor} />
            <Text style={styles.backRowText}>{menuBackLabel}</Text>
          </Pressable>
          <View style={styles.sheetRightGroup}>
            <Pressable onPress={() => void openMarkdownMemory()} style={styles.ghostBtn}>
              <Text style={styles.ghostBtnText}>高级文档</Text>
            </Pressable>
            <Pressable
              onPress={() => {
                setMemContent("");
                onNavigate({ kind: "memoryAdd" });
              }}
              style={styles.primaryBtn}
            >
              <Text style={styles.primaryBtnText}>+ 记住</Text>
            </Pressable>
          </View>
        </View>

        <TextInput
          style={styles.inlineInput}
          value={memQuery}
          onChangeText={setMemQuery}
          placeholder="搜索记忆内容或分类…"
          placeholderTextColor={textFaintColor}
        />

        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
          <Pressable
            onPress={() => setMemFilter("all")}
            style={[styles.filterChip, memFilter === "all" && styles.filterChipActive]}
          >
            <Text style={[styles.filterChipText, memFilter === "all" && styles.filterChipTextActive]}>
              全部 ({activeMemories.length})
            </Text>
          </Pressable>
          {MOBILE_MEMORY_CATEGORIES.map((cat) => (
            <Pressable
              key={cat.value}
              onPress={() => setMemFilter(cat.value)}
              style={[styles.filterChip, memFilter === cat.value && styles.filterChipActive]}
            >
              <Text
                style={[
                  styles.filterChipText,
                  memFilter === cat.value && styles.filterChipTextActive,
                ]}
              >
                {cat.label}
              </Text>
            </Pressable>
          ))}
        </ScrollView>

        {filteredMemories.length === 0 ? (
          <View style={styles.emptyCard}>
            <Text style={styles.emptyTitle}>暂无匹配的记忆</Text>
            <Text style={styles.emptySub}>点击右上角「+ 记住」添加长期偏好或规则。</Text>
          </View>
        ) : (
          filteredMemories.map((item) => (
            <Pressable
              key={item.id}
              onPress={() => onNavigate({ kind: "memoryAction", itemId: item.id })}
              style={({ pressed }) => [styles.card, pressed && styles.pressed]}
            >
              <View style={styles.cardHead}>
                <Text style={styles.badgeText}>
                  {mobileMemoryCategoryLabel(item.category)}
                  {item.pinned ? " · 置顶" : ""}
                </Text>
              </View>
              <Text style={styles.cardBody}>{item.content}</Text>
            </Pressable>
          ))
        )}

        {archivedMemories.length > 0 && (
          <View style={styles.card}>
            <Text style={styles.cardMeta}>最近移除（点击恢复）</Text>
            {archivedMemories.slice(0, 5).map((item) => (
              <Pressable
                key={item.id}
                disabled={actionBusy}
                onPress={() => {
                  if (actionBusy) return;
                  setActionBusy(true);
                  void runAction({
                    kind: "memory.item.restore",
                    botId: bot.id,
                    itemId: item.id,
                  })
                    .catch((e) => toast(e instanceof Error ? e.message : "恢复失败"))
                    .finally(() => setActionBusy(false));
                }}
                style={styles.archivedRow}
              >
                <Text style={styles.archivedText} numberOfLines={1}>
                  {item.content}
                </Text>
                <Text style={styles.ghostBtnText}>恢复</Text>
              </Pressable>
            ))}
          </View>
        )}
      </View>
    );
  }

  if (route.kind === "memoryAction") {
    const liveItem = bot.memoryItems.find((m) => m.id === route.itemId);
    if (!liveItem) {
      return (
        <View style={styles.sheetStack}>
          <Pressable onPress={() => onNavigate({ kind: "memory" })} style={styles.backRow}>
            <Icon name="chevron.left" size={14} color={accentColor} />
            <Text style={styles.backRowText}>返回记忆列表</Text>
          </Pressable>
          <View style={styles.emptyCard}>
            <Text style={styles.emptySub}>该记忆条目已移除。</Text>
          </View>
        </View>
      );
    }

    return (
      <>
        <Pressable onPress={() => onNavigate({ kind: "memory" })} style={styles.backRow}>
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回记忆列表</Text>
        </Pressable>
        <View style={styles.card}>
          <Text style={styles.cardBody}>{liveItem.content}</Text>
        </View>
        <SheetAction
          label="编辑记忆内容"
          symbol="pencil"
          onPress={() => {
            setEditMemCategory(liveItem.category);
            setEditMemContent(liveItem.content);
            onNavigate({ kind: "memoryEdit", itemId: liveItem.id });
          }}
        />
        <SheetAction
          label={liveItem.pinned ? "取消置顶" : "置顶该条记忆"}
          symbol="pin.fill"
          onPress={() => {
            if (actionBusy) return;
            setActionBusy(true);
            void runAction({
              kind: "memory.item.update",
              botId: bot.id,
              itemId: liveItem.id,
              category: null,
              content: null,
              pinned: !liveItem.pinned,
            })
              .then(() => onNavigate({ kind: "memory" }))
              .catch((e) => toast(e instanceof Error ? e.message : "操作失败"))
              .finally(() => setActionBusy(false));
          }}
        />
        <SheetAction
          label="移除该条记忆"
          destructive
          symbol="trash"
          onPress={() => {
            if (actionBusy) return;
            setActionBusy(true);
            void runAction({
              kind: "memory.item.delete",
              botId: bot.id,
              itemId: liveItem.id,
            })
              .then(() => onNavigate({ kind: "memory" }))
              .catch((e) => toast(e instanceof Error ? e.message : "移除失败"))
              .finally(() => setActionBusy(false));
          }}
        />
      </>
    );
  }

  if (route.kind === "memoryAdd") {
    return (
      <View style={styles.sheetStack}>
        <Pressable onPress={() => onNavigate({ kind: "memory" })} style={styles.backRow}>
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回记忆列表</Text>
        </Pressable>
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
          {MOBILE_MEMORY_CATEGORIES.map((cat) => (
            <Pressable
              key={cat.value}
              onPress={() => setMemCategory(cat.value)}
              style={[styles.filterChip, memCategory === cat.value && styles.filterChipActive]}
            >
              <Text
                style={[
                  styles.filterChipText,
                  memCategory === cat.value && styles.filterChipTextActive,
                ]}
              >
                {cat.label}
              </Text>
            </Pressable>
          ))}
        </ScrollView>
        <TextInput
          style={[styles.inlineInput, { minHeight: 84, textAlignVertical: "top" }]}
          value={memContent}
          onChangeText={setMemContent}
          placeholder="例如：回答先给结论，代码保持极简…"
          placeholderTextColor={textFaintColor}
          multiline
        />
        <Pressable
          disabled={memBusy || !memContent.trim()}
          onPress={() => void handleAddMemory()}
          style={[styles.primaryBtn, (memBusy || !memContent.trim()) && styles.sendBtnDisabled]}
        >
          <Text style={styles.primaryBtnText}>{memBusy ? "保存中…" : "记住"}</Text>
        </Pressable>
      </View>
    );
  }

  if (route.kind === "memoryEdit") {
    return (
      <View style={styles.sheetStack}>
        <Pressable onPress={() => onNavigate({ kind: "memory" })} style={styles.backRow}>
          <Icon name="chevron.left" size={14} color={accentColor} />
          <Text style={styles.backRowText}>返回记忆列表</Text>
        </Pressable>
        <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
          {MOBILE_MEMORY_CATEGORIES.map((cat) => (
            <Pressable
              key={cat.value}
              onPress={() => setEditMemCategory(cat.value)}
              style={[styles.filterChip, editMemCategory === cat.value && styles.filterChipActive]}
            >
              <Text
                style={[
                  styles.filterChipText,
                  editMemCategory === cat.value && styles.filterChipTextActive,
                ]}
              >
                {cat.label}
              </Text>
            </Pressable>
          ))}
        </ScrollView>
        <TextInput
          style={[styles.inlineInput, { minHeight: 84, textAlignVertical: "top" }]}
          value={editMemContent}
          onChangeText={setEditMemContent}
          placeholder="记忆内容…"
          placeholderTextColor={textFaintColor}
          multiline
        />
        <Pressable
          disabled={editMemBusy || !editMemContent.trim()}
          onPress={() => void handleSaveMemoryEdit(route.itemId)}
          style={[styles.primaryBtn, (editMemBusy || !editMemContent.trim()) && styles.sendBtnDisabled]}
        >
          <Text style={styles.primaryBtnText}>{editMemBusy ? "保存中…" : "保存修改"}</Text>
        </Pressable>
      </View>
    );
  }

  return (
    <View style={styles.sheetStack}>
      <Pressable
        onPress={() => confirmDiscardMd(() => onNavigate({ kind: "memory" }))}
        style={styles.backRow}
      >
        <Icon name="chevron.left" size={14} color={accentColor} />
        <Text style={styles.backRowText}>返回记忆列表</Text>
      </Pressable>
      <ScrollView horizontal showsHorizontalScrollIndicator={false} contentContainerStyle={styles.chipRow}>
        {(mdEntries.length > 0
          ? mdEntries
          : [{ key: "global", label: "全局记忆", scope: "global" as const, preview: "", hasContent: true, updatedAt: 0 }]
        ).map((entry) => (
          <Pressable
            key={entry.key}
            onPress={() => {
              if (entry.key === mdSelectedKey) return;
              confirmDiscardMd(() => void loadMarkdownEntry(bot.id, entry.key));
            }}
            style={[styles.filterChip, mdSelectedKey === entry.key && styles.filterChipActive]}
          >
            <Text
              style={[
                styles.filterChipText,
                mdSelectedKey === entry.key && styles.filterChipTextActive,
              ]}
            >
              {entry.label || entry.key}
            </Text>
          </Pressable>
        ))}
      </ScrollView>
      {mdLoading ? (
        <ActivityIndicator color={accentColor} style={{ marginVertical: 20 }} />
      ) : (
        <TextInput
          style={[styles.inlineInput, { minHeight: 180, textAlignVertical: "top" }]}
          value={mdContent}
          onChangeText={setMdContent}
          placeholder="# 长期记忆 Markdown…"
          placeholderTextColor={textFaintColor}
          multiline
        />
      )}
      <View style={styles.sheetNavRow}>
        <Pressable
          disabled={mdSaving || mdLoading}
          onPress={() => void handleSaveMarkdownEntry()}
          style={[styles.primaryBtn, { flex: 1 }]}
        >
          <Text style={styles.primaryBtnText}>{mdSaving ? "保存中…" : "保存文档"}</Text>
        </Pressable>
        {mdSelectedKey !== "global" && (
          <Pressable onPress={handleDeleteMarkdownEntry} style={styles.ghostBtn}>
            <Text style={[styles.ghostBtnText, { color: dangerColor }]}>删除作用域</Text>
          </Pressable>
        )}
      </View>
    </View>
  );
}
