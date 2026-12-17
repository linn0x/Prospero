import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { BotWorkQueue } from "../src/main/bot-work";
import { routeWork } from "../src/shared/bot-work";
import { mergeWork } from "../src/renderer/src/bots/ParallelWork";
import { extractBotQaEntries } from "../src/renderer/src/bots/BotQaListView";

let dir: string;
let queue: BotWorkQueue;
const parent = "primary";
const head = {
  agent: "codex",
  accountId: "account",
  model: "model",
  lifecycle: "active",
  kind: "structured",
  workspace: "main",
};
const workers = new Map<string, { status: string; text: string; answer?: string }>();
let next = 0;
const client = {
  bots: async () => ({
    ok: true,
    bots: [
      {
        kind: "master",
        id: "master",
        workspace: "main",
        agent: "codex",
        threads: [
          { sessionId: parent, channel: "desktop" },
          { sessionId: "other", channel: "desktop" },
          { sessionId: "im", channel: "feishu_group" },
        ],
      },
    ],
  }),
  session: async (id: string) => ({ ...head, id, status: workers.get(id)?.status ?? "idle" }),
  createAgentSession: vi.fn(async (input: Record<string, unknown>) => {
    const id = "test-" + ++next;
    workers.set(id, { status: "idle", text: "" });
    return { ...input, id };
  }),
  agentSend: vi.fn(async (id: string, input: { text: string }) => {
    const worker = workers.get(id)!;
    worker.text = input.text;
    worker.status = "running";
  }),
  agentInterrupt: vi.fn(async (id: string) => {
    workers.get(id)!.status = "idle";
  }),
  timeline: async (id: string) => ({
    items: [
      { turnId: "1", body: { kind: "tool", state: "failed" }, preview: "internal" },
      {
        turnId: "1",
        body: { kind: "message", role: "assistant", finalAnswer: true },
        preview: workers.get(id)?.answer,
      },
      { turnId: "1", body: { kind: "turn_end", finish: "completed" } },
    ],
  }),
  sessionLifecycle: vi.fn(async () => ({})),
};

function start() {
  queue = new BotWorkQueue(
    dir,
    () => client as unknown as ReturnType<ConstructorParameters<typeof BotWorkQueue>[1]>,
    () => {},
  );
  queue.start();
}
const submit = (prompt: string, after?: string) =>
  queue.command(parent, { kind: "submit", prompt, anchor: "", ...(after ? { after } : {}) });
const jobs = async () => (await queue.command(parent, { kind: "list" })).jobs;
const tick = async () => vi.advanceTimersByTimeAsync(1401);
function finish(id: string, answer: string) {
  Object.assign(workers.get(id)!, { status: "completed", answer });
}
beforeEach(() => {
  vi.useFakeTimers();
  vi.clearAllMocks();
  workers.clear();
  next = 0;
  dir = mkdtempSync(join(tmpdir(), "prospero-test-"));
  start();
});
afterEach(() => {
  queue.stop();
  vi.useRealTimers();
  rmSync(dir, { recursive: true, force: true });
});

describe("desktop master task routing", () => {
  it("starts independent workers concurrently, survives reload and returns out of order to the right prompt", async () => {
    await Promise.all(["飞书待办", "审查代码", "整理会议"].map((q) => submit(q)));
    await tick();
    expect((await jobs()).map((j) => j.state)).toEqual(["running", "running", "running"]);
    expect(new Set(client.createAgentSession.mock.calls.map(([input]) => input.workspace)).size).toBe(3);
    for (const [input] of client.createAgentSession.mock.calls) {
      expect(input).toMatchObject({
        approvalPolicy: "strict",
        autoApprove: false,
        agent: "codex",
        model: "model",
        accountId: "account",
      });
    }
    queue.stop();
    start();
    await tick();
    expect(client.agentSend).toHaveBeenCalledTimes(3);
    finish("test-2", "second");
    await tick();
    expect((await jobs()).map((j) => j.state)).toEqual(["running", "done", "running"]);
    finish("test-3", "third");
    finish("test-1", "first");
    await tick();
    const entries = extractBotQaEntries(mergeWork([], await jobs()));
    expect(entries.map((e) => [e.question.body, e.answers[0]?.text])).toEqual([
      ["飞书待办", "first"],
      ["审查代码", "second"],
      ["整理会议", "third"],
    ]);
    expect(JSON.stringify(entries)).not.toContain("internal");
    expect((await queue.command("other", { kind: "list" })).jobs).toEqual([]);
    if (process.platform !== "win32") expect(statSync(join(dir, "bot-work-v1.json")).mode & 0o077).toBe(0);
  });
  it("retries a busy archive without repeating the question", async () => {
    await submit("one");
    await tick();
    client.sessionLifecycle.mockRejectedValueOnce(new Error("busy"));
    finish("test-1", "answer");
    await tick();
    expect((await jobs())[0]?.result).toBe("answer");
    await tick();
    expect(client.sessionLifecycle.mock.calls).toEqual([
      ["test-1", true],
      ["test-1", true],
    ]);
    expect(client.agentSend).toHaveBeenCalledTimes(1);
  });
  it("limits concurrency, releases a slot on completion and can cancel queued work", async () => {
    for (let i = 0; i < 7; i++) await submit("T" + i);
    await tick();
    expect(workers.size).toBe(5);
    const all = await jobs();
    await queue.command(parent, { kind: "cancel", id: all[5]!.id });
    finish("test-2", "ok");
    await tick();
    expect(workers.size).toBe(6);
    expect(workers.get("test-6")!.text).toContain("T6");
    expect((await jobs())[5]?.state).toBe("cancelled");
  });
  it("routes status, unique follow-ups and explicit controls while preserving ambiguity", async () => {
    await submit("飞书待办");
    await submit("审查代码");
    await submit("整理会议");
    const all = await jobs();
    expect(routeWork("第二个问题：整理会议", all)).toEqual({ kind: "task" });
    expect(routeWork("今天星期几", all).kind).toBe("chat");
    expect(routeWork("现在都有什么在跑", all).kind).toBe("status");
    expect(routeWork("飞书只看最近三天", all)).toEqual({ kind: "task", after: all[0]!.id });
    expect(routeWork("代码那个先停一下", all)).toEqual({ kind: "pause", id: all[1]!.id });
    expect(routeWork("第二个先停一下", all)).toEqual({ kind: "pause", id: all[1]!.id });
    expect(routeWork("取消第三条", all)).toEqual({ kind: "cancel", id: all[2]!.id });
    expect(routeWork("取消 #2", all)).toEqual({ kind: "cancel", id: all[1]!.id });
    expect(routeWork("那个先停一下", all).kind).toBe("choose");
    expect(routeWork("分析一下代码为什么会停止", all).kind).toBe("task");
  });
  it("waits only for a related task, never adds unrelated results", async () => {
    await submit("first");
    await tick();
    const [first] = await jobs();
    await submit("follow", first!.id);
    await submit("independent");
    await tick();
    expect(workers.size).toBe(2);
    finish("test-2", "private");
    finish("test-1", "answer");
    await tick();
    expect(workers.get("test-3")?.text).toContain("answer");
    expect(workers.get("test-3")?.text).not.toContain("private");
  });
  it("isolates approvals and interrupts only the selected session, restarts on resume", async () => {
    await submit("one");
    await submit("two");
    await tick();
    workers.get("test-1")!.status = "waiting_permission";
    await tick();
    const [first] = await jobs();
    expect(first?.state).toBe("waiting");
    await queue.command(parent, { kind: "pause", id: first!.id });
    await tick();
    await tick();
    expect(client.agentInterrupt.mock.calls).toEqual([["test-1"]]);
    expect((await jobs()).map((j) => j.state)).toEqual(["paused", "running"]);
    await queue.command(parent, { kind: "resume", id: first!.id });
    await tick();
    expect((await jobs())[0]?.worker).toBe("test-3");
    await queue.command(parent, { kind: "cancel", id: first!.id });
    await tick();
    await tick();
    expect((await jobs())[0]?.state).toBe("cancelled");
  });
  it("rejects Feishu and unknown parents, invalid caps and cross-thread actions", async () => {
    await expect(queue.command("im", { kind: "submit", prompt: "test", anchor: "" })).rejects.toThrow();
    await expect(queue.command("other-id", { kind: "submit", prompt: "test", anchor: "" })).rejects.toThrow();
    await expect(queue.command(parent, { kind: "limit", value: 10 })).rejects.toThrow();
    const [j] = (await submit("one")).jobs;
    await expect(queue.command("other", { kind: "cancel", id: j!.id })).rejects.toThrow();
    expect(readFileSync(join(dir, "bot-work-v1.json"), "utf8")).not.toContain("dataB64");
  });
});
