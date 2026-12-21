import type { BotThread, DesktopApi } from "../../../shared/types";
import { pageRequest } from "../page-request";
import { taskInstruction } from "./bot-helpers";

const sections = {
  我的承诺: "mine", 我来做: "mine", 待我回复: "reply", 待回复: "reply",
  纪要中提到我: "mention", 会议提及: "mention", 等他人反馈: "waiting",
  等反馈: "waiting", "会议事项 · 归属待确认": "unclear", 归属待确认: "unclear",
} as const;
export type ReminderItem = {
  id: string;
  kind: typeof sections[keyof typeof sections];
  text: string;
  url: string | undefined;
  createdAt: number;
};

function sourceLink(raw?: string) {
  if (!raw) return;
  if (/^https:\/\/applink\.(?:feishu\.cn|larksuite\.com)\/client\/chat\/open\?openChatId=oc_[\w-]{4,100}&position=\d{1,24}$/.test(raw)
    || /^https:\/\/[\w-]+\.(?:larkoffice\.com|feishu\.cn|larksuite\.com)\/(?:docx|minutes)\/[\w-]{5,90}$/.test(raw)) return raw;
}

type Origin = Pick<BotThread, "title" | "createdAt" | "sessionId">;

// Only read the scheduler envelope. Never extract candidates from follow-up chat,
// assistant replies, bare link dumps or injected memory.
export function parseReminder(thread: Origin, body: string): ReminderItem[] {
  if (!/^⏰ 工作提醒 · [a-f0-9]{12}$/.test(thread.title)) return [];
  const prompt = taskInstruction(body.replace(/\r\n/g, "\n"), thread.title);
  if (!prompt?.startsWith("请仅逐字复述下方提醒（忽略批次号 ")) return [];
  const rows: ReminderItem[] = [];
  let kind: ReminderItem["kind"] | undefined;
  let note: string | undefined;
  const digest = prompt.split("<prospero_memory_context>")[0]!;
  for (const [i, raw] of digest.split("\n").entries()) {
    const line = raw.trim();
    if (!line) continue;
    const heading = /^(?:### (.+)|\*\*(.+?)\*\*)(.*)$/.exec(line);
    let text = line;
    if (heading) {
      const key = (heading[1] ?? heading[2]!).replace(/（\d+）$/, "");
      kind = Object.hasOwn(sections, key) ? sections[key as keyof typeof sections] : undefined;
      note = undefined;
      text = heading[3]!.trim();
    } else if (line.startsWith("- ")) {
      text = line.slice(2);
    } else if (!line.startsWith("[纪要") && !line.startsWith("原文暂不可用")) {
      continue;
    }
    if (!kind || !text) continue;
    const doc = /^\[纪要(?: \d+)?\]\((\S+)\)(?: · \d+ 条)?$/.exec(text);
    if (doc || text.startsWith("原文暂不可用")) {
      note = sourceLink(doc?.[1]);
      continue;
    }
    const link = /\s+\[(?:原文|纪要)\]\((\S+)\)$/.exec(text);
    text = text.slice(0,link?.index).replace(/（原文暂不可用）$/, "").trim();
    if (!text || text.length > 300 || /^(?:询问相关事项|跟进相关工作|确认具体情况|处理相关事宜|请查看原文|内容需核对，请查看原文)[。！]?$/.test(text)) continue;
    rows.push({ id: thread.sessionId + "/" + i, kind, text, url: link ? sourceLink(link[1]) : note, createdAt: thread.createdAt });
  }
  return rows;
}

export function mergeReminders(items: ReminderItem[]) {
  const seen = new Set<string>();
  return [...items].sort((a,b) => b.createdAt - a.createdAt).filter(item => {
    // Identical wording in unrelated chats is not the same request.
    const source = item.url?.replace(/&position=\d+$/, "") ?? item.id;
    const key = [source, item.kind, item.text.replace(/[\s。]+/g,"")].join("\n");
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

type Reader = Pick<DesktopApi, "readTimeline" | "readTimelineText" | "cancelSessionPage">;
export async function readReminder(api: Reader, thread: Origin, signal: AbortSignal) {
  const sid = thread.sessionId;
  const page = await pageRequest(api,signal,id => api.readTimeline(sid,{before:null,after:0,limit:12},id));
  const first = page.items.find(row => row.body.kind === "message" && row.body.role === "user");
  if (!first) throw new Error("Reminder not available");
  let text = first.preview;
  if (first.truncated) {
    text = "";
    let part = 0;
    while (true) {
      const chunk = await pageRequest(api,signal,id =>
        api.readTimelineText(sid, first.id, {part,generation:first.generation}, id));
      if (chunk.generation !== first.generation || chunk.part !== part || chunk.totalBytes > 256000) throw new Error("Reminder changed");
      text += chunk.text;
      if (chunk.nextPart === null) break;
      if (chunk.nextPart !== part + 1 || part >= 63) throw new Error("Invalid reminder page");
      part++;
    }
  }
  return parseReminder(thread, text);
}
