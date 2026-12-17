import { describe, expect, it } from "vitest";
import type { PublicBot } from "@prospero/protocol";
import type { AssistantItem, ChatItem } from "../src/lib/chat-model";
import { assistantConversation, isReminderInstruction } from "../src/lib/assistant-conversation";
import { conversationLinks } from "../src/lib/assistant-list";
import { draftKeyFor, editDraft, EMPTY_DRAFT } from "../src/lib/assistant-draft";

const reply: AssistantItem = {
  type: "assistant",
  key: "a",
  msgId: "reply",
  text: "已整理",
  reasoning: "内部分析",
  done: false,
};
const end = { type: "turn-end", key: "end", msgId: "reply" } as const;

describe("assistant conversation", () => {
  it("keeps final replies only and leaves the coding transcript untouched", () => {
    const items: ChatItem[] = [
      { ...reply, phase: "commentary", key: "c", text: "先检查" },
      { type: "tool", key: "t", tool: "bash", callId: "1", state: "failed", input: "命令", result: "原始输出" },
      { ...reply, phase: "final_answer", finish: { costUsd: 1 } },
    ];
    expect(assistantConversation(items)).toEqual([]);
    const result = assistantConversation([...items, { ...end, msgId: "other" }]);
    expect(result).toEqual([{ ...reply, reasoning: "", done: true }]);
    expect(items[2]).toMatchObject({ reasoning: "内部分析", finish: { costUsd: 1 } });
  });

  it("supports unphased replies across multiple turns, with safe error and interruption notices", () => {
    const rows = assistantConversation([
      reply,
      end,
      { ...end, finish: "interrupted" },
      { type: "error", key: "e", message: "sensitive" },
    ]);
    expect(rows.map((row) => row.type === "assistant" && row.text)).toEqual([
      "已整理",
      "已停止回复。",
      "暂时无法回复，请稍后重试。",
    ]);
    expect(assistantConversation([{ ...reply, phase: "commentary" }, end])[0]).toMatchObject({
      text: "这次没能完成，请稍后重试。",
    });
  });

  it("preserves requests that still need a response", () => {
    const permission = {
      type: "permission",
      key: "p",
      reqId: "p",
      action: "read",
      summary: "确认读取",
      resources: [],
    } as const;
    const question = { type: "question", key: "q", reqId: "q", questions: [] } as const;
    const p = { ...permission, resources: [] };
    const q = { ...question, questions: [] };
    expect(assistantConversation([p, q])).toEqual([p, q]);
    expect(
      assistantConversation([
        { ...p, resolved: "reject" },
        { ...q, cancelled: true },
      ]),
    ).toEqual([]);
  });

  it("recognizes only the matching scheduled thread and handles truncated Unicode titles", () => {
    const text = "[后台任务: 提醒]\n请复述";
    expect(isReminderInstruction(text, "⏰ 提醒")).toBe(true);
    expect(isReminderInstruction(text, "⏰ 其他")).toBe(false);
    expect(isReminderInstruction(text)).toBe(false);
    const long = "🍎".repeat(28);
    expect(isReminderInstruction("[后台任务: " + long + "会]\n提醒", "⏰ " + long + "…")).toBe(true);
  });
});

describe("assistant home", () => {
  const bot = {
    kind: "master",
    id: "1",
    name: "主助理",
    threads: [
      {
        id: "r",
        title: "⏰ 提醒",
        messageCount: 1,
        updatedAt: 30,
        lastMessagePreview: "[后台任务: 提醒]\n请复述",
      },
      {
        id: "g",
        title: "讨论",
        chatName: "项目组",
        messageCount: 3,
        updatedAt: 10,
        lastMessagePreview: "周会结论",
      },
    ],
  } as unknown as PublicBot;
  it("keeps the primary entry separate from recent threads and filters by preview", () => {
    const { assistants, recent } = conversationLinks([bot], "");
    expect(assistants).toHaveLength(1);
    expect(assistants[0].thread).toBeUndefined();
    expect(recent.map((r) => r.thread?.id)).toEqual(["r", "g"]);
    expect(recent[0].preview).not.toContain("请复述");
    expect(conversationLinks([bot], " 周会 ").recent[0].title).toBe("项目组");
    expect(conversationLinks([bot], "主助理").recent).toHaveLength(2);
  });
  it("keeps a new notice with its own thread and never double counts it", () => {
    const withNotice = {
      ...bot,
      latestProactiveNotice: { threadId: "g", read: false, createdAt: 50, summary: "有新消息" },
    } as PublicBot;
    expect(conversationLinks([withNotice], "").recent[0]).toMatchObject({
      thread: { id: "g" },
      preview: "有新消息",
      unread: 1,
    });
  });
  it("isolates text and attachments across hosts, assistants and threads", () => {
    const key = draftKeyFor("a", "1");
    expect(key).toBe(draftKeyFor("a", "1", { id: "main", isPrimary: true }));
    const side = draftKeyFor("a", "1", { id: "r", isPrimary: false });
    const draft = { text: "草稿", images: [{ uri: "file:test" }] } as typeof EMPTY_DRAFT;
    const all = editDraft({}, key, () => draft);
    expect(all[side]).toBeUndefined();
    expect(all[draftKeyFor("b", "1")]).toBeUndefined();
    expect(all[draftKeyFor("a", "2")]).toBeUndefined();
    const both = editDraft(all, side, () => ({ ...EMPTY_DRAFT, text: "其他" }));
    expect(editDraft(both, side, () => EMPTY_DRAFT)).toEqual({ [key]: draft });
  });
});
