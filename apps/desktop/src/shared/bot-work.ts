import type { Destination, Dispatch } from "./reminder-dispatch";
import type { AttachmentInput } from "@prospero/protocol/rust-daemon";

export type WorkState =
  | "queued"
  | "starting"
  | "running"
  | "waiting"
  | "pausing"
  | "cancelling"
  | "paused"
  | "cancelled"
  | "failed"
  | "done";
export interface BotWork {
  id: string;
  number: number;
  parent: string;
  anchor: string;
  prompt: string;
  state: WorkState;
  createdAt: number;
  updatedAt: number;
  worker?: string;
  dispatch?: Dispatch;
  after?: string;
  result?: string;
}
export type WorkControl = "pause" | "resume" | "cancel" | "retry";
export type WorkCommand =
  | { kind: "reminders" }
  | { kind: "delegate"; dispatch: Dispatch }
  | { kind: "list" }
  | { kind: "limit"; value: number }
  | { kind: "submit"; prompt: string; anchor: string; after?: string; attachments?: AttachmentInput[] }
  | { kind: WorkControl; id: string };
export type WorkChange = Pick<BotWork, "parent">;
export type WorkView = { jobs: BotWork[]; limit: number; destinations?: Destination[] };
export function occupiesSlot(state: WorkState): boolean {
  return ["starting", "running", "waiting", "pausing", "cancelling"].includes(state);
}

export type WorkRoute =
  | { kind: "chat" | "status" | "choose" }
  | { kind: "task"; after?: string }
  | { kind: WorkControl; id: string };

// Match only explicit references or a unique topic. Never guess which worker to interrupt.
export function routeWork(input: string, jobs: readonly BotWork[]): WorkRoute {
  const text = input
    .trim()
    .replace(
      /第([一二三四五六七八九十])(?=个|条|项)/g,
      (_, n: string) => "第" + String("零一二三四五六七八九十".indexOf(n)),
    );
  if (
    /^(?:现在|目前)?(?:都有|有)?(?:什么|哪些|多少)?(?:任务)?(?:在跑|在运行|正在运行|任务进度|任务状态|并行任务|在处理)(?:的任务)?[？?。]*$|^\/status$/i.test(
      text,
    )
  )
    return { kind: "status" };
  if (/^(?:你好|您好|早上好|谢谢|hi|hello|thanks|今天星期几|今天几号|你是谁|你能做什么)[！!？?。]*$/i.test(text))
    return { kind: "chat" };
  const ordinal = text.match(
    /^(?:(?:请|帮我)?(?:取消|暂停|停止|恢复|重试|追问)\s*(?:任务)?\s*)?(#|第)(\d+)(?:个|号|条|项|\b)/,
  );
  const active = jobs.filter((j) => occupiesSlot(j.state) || j.state === "queued" || j.state === "paused");
  const verb = text.match(
    /^(?:请|帮我)?(?:把)?(?:(?:飞书|代码|会议|纪要|日历|邮件|文档|周报|项目|待办)?(?:那个|那条|这条|那项|任务)|#\d+|第\d+(?:个|条|项)(?:任务)?)?\s*(暂停|先停一下|停一下|取消|停止|继续运行|恢复|重试)(?:一下|任务|第?\d+(?:个|条|项)?|#\d+|那个|\s)*[。！!]*$/,
  )?.[1];
  const follow =
    /^(?:接着|继续刚才|刚才的|上一个|上一条|上面|这个呢|然后呢|详细说|展开说|为什么[？?。]*$|改成|缩小到|只看|再补充|基于上面|把刚才)|(?:那个|那条|这条|那项|只看|改成|补充一下)/.test(
      text,
    );
  // A numbered list of new questions is not a reference to old answers.
  const explicit = verb || follow || /^追问|^#/.test(text) ? ordinal : null;
  const topics = ["飞书", "代码", "会议", "纪要", "日历", "邮件", "文档", "周报", "项目", "待办"].filter((key) =>
    text.includes(key),
  );
  const candidates =
    verb === "重试"
      ? jobs.filter((j) => j.state === "failed")
      : verb && /恢复|继续/.test(verb)
        ? active.filter((j) => j.state === "paused")
        : verb
          ? active
          : jobs;
  const related = candidates.filter((j) => topics.some((key) => j.prompt.includes(key)));
  let target = explicit
    ? explicit[1] === "#"
      ? jobs.find((j) => j.number === Number(explicit[2]))
      : candidates[Number(explicit[2]) - 1]
    : undefined;
  if (!explicit && (verb || follow)) {
    if (topics.length) target = related.length === 1 || !verb ? related.at(-1) : undefined;
    else if (verb) target = candidates.length === 1 ? candidates[0] : undefined;
    else if (active.length <= 1 || /上一个|上一条/.test(text)) target = jobs.at(-1);
  }
  if (verb || explicit || (follow && jobs.length)) {
    if (!target) return { kind: "choose" };
    if (verb) {
      const kind = /取消|停止/.test(verb)
        ? "cancel"
        : /恢复|继续/.test(verb)
          ? "resume"
          : verb === "重试"
            ? "retry"
            : "pause";
      return { kind, id: target.id };
    }
    return { kind: "task", after: target.id };
  }
  return { kind: "task" };
}
