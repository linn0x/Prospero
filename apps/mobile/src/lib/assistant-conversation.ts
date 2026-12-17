import type { AgentEventBody } from "@prospero/protocol";
import type { AssistantItem, ChatItem } from "./chat-model";

export function isAssistantEvent(event: AgentEventBody): boolean {
  return event.kind !== "text.delta" || event.phase !== "commentary";
}

// Desktop schedules create a titled side conversation. Never hide a user's
// own message just because it contains the same bracketed prefix.
export function isReminderInstruction(text: string, title?: string): boolean {
  if (!title?.startsWith("⏰ ")) return false;
  const name = /^\[后台任务: ([^\r\n]+)\]\r?\n/.exec(text)?.[1];
  if (!name) return false;
  const chars = Array.from(name);
  return title.slice(2) === chars.slice(0, 28).join("") + (chars.length > 28 ? "…" : "");
}

/** Project only the reader-facing conversation. Retain raw events for the coding view. */
export function assistantConversation(items: readonly ChatItem[], title?: string): ChatItem[] {
  const rows: ChatItem[] = [];
  let answer: AssistantItem | undefined;
  let last: AssistantItem | undefined;
  let failure: string | undefined;
  let pending = false;
  for (const item of items) {
    switch (item.type) {
      case "user":
        if (!isReminderInstruction(item.text, title)) rows.push(item);
        break;
      case "permission":
        if (item.resolved === undefined && item.auto === undefined) {
          rows.push(item);
          pending = true;
        }
        break;
      case "question":
        if (item.answers === undefined && !item.cancelled) {
          rows.push(item);
          pending = true;
        }
        break;
      case "assistant":
        if (item.phase === "commentary" || !item.text.trim()) break;
        if (item.phase === "final_answer") answer = item;
        last = item;
        break;
      case "error":
        failure = item.key;
        break;
      case "turn-end": {
        // Some adapters use an unphased message with the end event's message ID.
        const final = answer ?? (last?.msgId === item.msgId ? last : undefined);
        const stopped = ["interrupted", "cancelled", "canceled"].includes(item.finish ?? "");
        if (final && !stopped && !["failed", "error"].includes(item.finish ?? "")) {
          rows.push({
            type: "assistant",
            key: final.key,
            msgId: final.msgId,
            text: final.text,
            reasoning: "",
            done: true,
          });
        } else if (!pending) {
          rows.push({
            type: "assistant",
            key: item.key,
            msgId: item.msgId,
            reasoning: "",
            done: true,
            text: stopped ? "已停止回复。" : "这次没能完成，请稍后重试。",
          });
        }
        answer = last = undefined;
        failure = undefined;
        pending = false;
        break;
      }
    }
  }
  if (failure && !pending) {
    rows.push({
      type: "assistant",
      key: failure,
      msgId: failure,
      text: "暂时无法回复，请稍后重试。",
      reasoning: "",
      done: true,
    });
  }
  return rows;
}
