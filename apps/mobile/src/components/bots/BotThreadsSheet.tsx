import { useMemo, useState } from "react";
import { Alert, Pressable, Text, View } from "react-native";
import type { BotAction, BotActionResult, BotThread, PublicBot } from "@prospero/protocol";
import { Icon } from "@/components/Icon";
import { SheetAction } from "@/components/Sheet";
import { toast } from "@/components/Toast";
import {
  formatMobileThreadPreview,
  mobileThreadChannelLabel,
  sortMobileBotThreads,
} from "@/lib/bot-helpers";
import type { BotWorkbenchStyles } from "./styles";

export function BotThreadsSheet({
  bot,
  activeThread,
  accentColor,
  dangerColor,
  styles,
  runAction,
  onSelectThread,
  onClearSelectedThread,
  onBack,
  onClose,
}: {
  bot: PublicBot;
  activeThread: BotThread | undefined;
  accentColor: string;
  dangerColor: string;
  styles: BotWorkbenchStyles;
  runAction: (action: BotAction) => Promise<BotActionResult>;
  onSelectThread: (threadId: string) => void;
  onClearSelectedThread: (botId: string) => void;
  onBack: () => void;
  onClose: () => void;
}) {
  const [creating, setCreating] = useState(false);
  const [archivingId, setArchivingId] = useState<string | null>(null);

  const sortedThreads = useMemo(() => sortMobileBotThreads(bot.threads), [bot.threads]);

  const handleCreate = () => {
    if (creating) return;
    setCreating(true);
    void runAction({ kind: "thread.create", botId: bot.id, title: null })
      .then((res) => {
        if (res.thread) {
          onSelectThread(res.thread.id);
        }
        onClose();
      })
      .catch((e) => toast(e instanceof Error ? e.message : "新建失败"))
      .finally(() => setCreating(false));
  };

  return (
    <>
      <Pressable onPress={onBack} style={styles.backRow}>
        <Icon name="chevron.left" size={14} color={accentColor} />
        <Text style={styles.backRowText}>返回菜单</Text>
      </Pressable>
      <SheetAction
        label={creating ? "正在创建分支话题…" : "新建分支话题"}
        detail="独立推进专项问题，不打乱主对话"
        symbol="plus"
        onPress={handleCreate}
      />
      {sortedThreads.map((thr) => (
        <View key={thr.id} style={styles.threadActionRow}>
          <View style={{ flex: 1 }}>
            <SheetAction
              label={
                thr.isPrimary
                  ? `${thr.id === activeThread?.id ? "✓ " : ""}主对话（永续）`
                  : `${thr.id === activeThread?.id ? "✓ " : ""}${thr.chatName || thr.title}`
              }
              detail={formatMobileThreadPreview(thr)}
              symbol={thr.isPrimary ? "pin.fill" : "bubble.left.and.text.bubble.right"}
              onPress={() => {
                onSelectThread(thr.id);
                onClose();
              }}
            />
            <View style={styles.threadBadges}>
              <View style={styles.channelBadge}>
                <Text style={styles.channelBadgeText}>{mobileThreadChannelLabel(thr)}</Text>
              </View>
              {thr.unreadCount > 0 && (
                <View style={styles.unreadBadgePill}>
                  <Text style={styles.unreadBadgeText}>{thr.unreadCount} 未读</Text>
                </View>
              )}
            </View>
          </View>
          {!thr.isPrimary && (
            <Pressable
              accessibilityRole="button"
              accessibilityLabel={`删除分支 ${thr.title}`}
              disabled={archivingId === thr.id}
              onPress={() => {
                Alert.alert("删除分支话题", `确定删除「${thr.chatName || thr.title}」吗？`, [
                  { text: "取消", style: "cancel" },
                  {
                    text: "删除",
                    style: "destructive",
                    onPress: () => {
                      if (archivingId) return;
                      setArchivingId(thr.id);
                      void runAction({
                        kind: "thread.archive",
                        botId: bot.id,
                        threadId: thr.id,
                      })
                        .then(() => {
                          if (activeThread?.id === thr.id) {
                            onClearSelectedThread(bot.id);
                          }
                          toast("已删除分支话题");
                        })
                        .catch((e) => toast(e instanceof Error ? e.message : "删除失败"))
                        .finally(() => setArchivingId(null));
                    },
                  },
                ]);
              }}
              style={styles.threadDeleteBtn}
            >
              <Icon name="trash" size={15} color={dangerColor} />
            </Pressable>
          )}
        </View>
      ))}
    </>
  );
}
