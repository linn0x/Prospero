import type { BotThread, PublicBot } from "@prospero/protocol";
import { formatMobileThreadPreview } from "./bot-helpers";

export type ConversationLink = {
  bot: PublicBot;
  thread?: BotThread;
  title: string;
  preview: string;
  updated: number;
  unread: number;
};

/** Keep a stable entry for each assistant and deep-link every preview to its own thread. */
export function conversationLinks(bots: readonly PublicBot[], query: string) {
  const assistants: ConversationLink[] = [];
  const recent: ConversationLink[] = [];
  const needle = query.trim().toLowerCase();
  for (const bot of bots) {
    const primary = bot.threads.find((thread) => thread.isPrimary);
    for (const thread of [primary, ...bot.threads.filter((t) => !t.isPrimary)]) {
      const isMain = thread === primary;
      const title = isMain ? bot.name : (thread?.chatName || thread?.title || bot.name).replace(/^⏰\s*/, "");
      const notice =
        thread && bot.latestProactiveNotice?.threadId === thread.id ? bot.latestProactiveNotice : undefined;
      const preview =
        notice?.summary ||
        (thread?.messageCount
          ? formatMobileThreadPreview(thread)
          : isMain
            ? bot.description || "开始对话"
            : "打开对话");
      if (needle && ![title, bot.name, preview].some((s) => s.toLowerCase().includes(needle))) continue;
      const unread = Math.max(thread?.unreadCount ?? 0, notice && !notice.read ? 1 : 0);
      const updated = Math.max(thread?.messageCount ? thread.updatedAt : 0, notice?.createdAt ?? 0);
      (isMain ? assistants : recent).push({ bot, thread, title, preview, unread, updated });
    }
  }
  assistants.sort(
    (a, b) => Number(b.bot.kind === "master") - Number(a.bot.kind === "master") || b.updated - a.updated,
  );
  recent.sort((a, b) => b.updated - a.updated);
  return { assistants, recent };
}
