import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { occupiesSlot, routeWork, type BotWork, type WorkCommand, type WorkView } from "../../../shared/bot-work";
import type { AttachmentInput } from "@prospero/protocol/rust-daemon";
import type { ChatTimelineItem } from "../chat-events";
import { useLocale } from "../locale";

const empty: WorkView = { jobs: [], limit: 5 };

// The parent transcript and Rust cursor remain untouched. Interleave local turns
// by the last real turn that existed when each request was submitted.
export function mergeWork(items: ChatTimelineItem[], jobs: BotWork[]): ChatTimelineItem[] {
  if (!jobs.length) return items;
  const anchors = new Set(items.map((i) => i.key));
  const groups = new Map<string, BotWork[]>();
  for (const job of jobs) {
    const key = job.dispatch ? items.at(-1)?.key ?? "" : anchors.has(job.anchor) ? job.anchor : "";
    const group = groups.get(key) ?? [];
    group.push(job);
    groups.set(key, group);
  }
  const out: ChatTimelineItem[] = [];
  const append = (key: string) => {
    for (const job of groups.get(key) ?? []) {
      const completed = !occupiesSlot(job.state) && job.state !== "queued";
      out.push({
        key: "work:" + job.id,
        ordinal: out.length,
        event: {
          kind: "conversation.turn",
          completed,
          work: job,
          finish: job.state,
          users: [{ text: job.prompt || "📎" }],
          outcomes: job.result ? [{ kind: "assistant.text", phase: "final_answer", text: job.result }] : [],
        },
      });
    }
  };
  append("");
  for (const item of items) {
    out.push({ ...item, ordinal: out.length });
    append(item.key);
  }
  return out;
}

export function useParallelWork(parent: string | undefined) {
  const { t } = useLocale();
  const [view, setView] = useState<WorkView>(empty);
  const [replies, setReplies] = useState<BotWork[]>([]);
  const [error, setError] = useState("");
  const serial = useRef(0);
  const active = Boolean(parent && typeof window !== "undefined" && window.prospero?.botWork);
  const run = useCallback(
    async (action: WorkCommand) => {
      if (!parent) return;
      const id = ++serial.current;
      const data = await window.prospero.botWork(parent, action);
      if (id === serial.current) {
        setView(data);
        setError("");
      }
    },
    [parent],
  );
  useEffect(() => {
    setView(empty);
    setReplies([]);
    setError("");
    if (!active) return;
    const sync = (change?: { parent: string }) => {
      if (!change || change.parent === parent) {
        void run({ kind: "list" }).catch(() =>
          setError(t("暂时无法加载最新消息。", "Unable to load the latest messages.")),
        );
      }
    };
    const unsubscribe = window.prospero.onBotWorkChanged(sync);
    sync();
    return () => {
      serial.current++;
      unsubscribe();
    };
  }, [active, run, t, parent]);
  const history = useMemo(() => view.jobs.filter((job) => job.parent === parent), [view, parent]);
  const jobs = useMemo(
    () => [...history, ...replies.filter((j) => j.parent === parent)].sort((a, b) => a.createdAt - b.createdAt),
    [history, replies, parent],
  );
  const submit = async (prompt: string, attachments: AttachmentInput[], anchor: string) => {
    if (!active || !parent) return false;
    const route = attachments.length ? { kind: "task" as const } : routeWork(prompt, history);
    if (route.kind === "chat") return false;
    if (route.kind === "task") {
      await run({ kind: "submit", prompt, attachments, anchor, ...(route.after ? { after: route.after } : {}) });
      return true;
    }
    // Conversational acknowledgements are local and never enter another prompt.
    const reply = (result: string) => {
      const now = Date.now();
      const item: BotWork = {
        id: crypto.randomUUID(),
        number: 0,
        parent,
        anchor,
        prompt,
        result,
        state: "done",
        createdAt: now,
        updatedAt: now,
      };
      setReplies((previous) => [...previous, item]);
    };
    if (route.kind === "choose") {
      reply(t("你指的是哪件事？可以说一下主题。", "Which one do you mean? You can tell me the topic."));
    } else if (route.kind === "status") {
      const pending = history.filter((j) => occupiesSlot(j.state) || j.state === "queued");
      reply(
        pending.length
          ? t("我还在看这些内容：", "I’m still looking at:") +
              "\n" +
              pending.map((j) => "- " + (j.prompt || "📎").slice(0, 60).replace(/[\r\n]/g, " ")).join("\n")
          : t("现在没有正在处理的内容。", "Nothing is in progress right now."),
      );
    } else if ("id" in route) {
      await run(route);
      reply(
        route.kind === "pause"
          ? t("好，先停一下。", "Okay, I’ll pause here.")
          : route.kind === "cancel"
            ? t("好，这件事就到这里。", "Okay, I’ll stop there.")
            : t("好，我再看一下。", "Okay, I’ll take another look."),
      );
    }
    return true;
  };
  return { active, jobs, submit, error };
}
