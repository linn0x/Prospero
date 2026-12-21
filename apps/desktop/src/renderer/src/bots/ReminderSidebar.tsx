import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogDescription,
  DialogFooter,
} from "../components/ui/dialog";
import { MarkdownContent } from "../chat/MarkdownContent";
import { Button } from "../components/ui/button";
import { DispatchForm, useDispatchBoard } from "./ReminderDispatch";
import { occupiesSlot, type BotWork, type WorkCommand } from "../../../shared/bot-work";
import { useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { ArrowUpRight, Check, ChevronDown, ListChecks, MessagesSquare, Search, X } from "lucide-react";
import type { PublicBot } from "../../../shared/types";
import { useLocale } from "../locale";
import { mergeReminders, readReminder, type ReminderItem } from "./reminder-items";
import "./reminder-sidebar.css";

const doneStorage = "prospero.reminders.done.v1";
const claimedStorage = "prospero.reminders.claimed.v1";

function readIds(storageKey: string) {
  try {
    const value: unknown = JSON.parse(localStorage.getItem(storageKey) ?? "[]");
    if (Array.isArray(value)) return new Set<string>(value.filter((id) => typeof id === "string"));
  } catch {
    /* A disabled store should not block reading. */
  }
  return new Set<string>();
}

function useReminders(bot: PublicBot) {
  const cache = useRef(new Map<string, ReminderItem[]>());
  const [rows, setRows] = useState<ReminderItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [failed, setFailed] = useState(false);
  const [attempt, retry] = useState(0);
  const names = new Set(bot.tasks.map((task) => "⏰ " + task.name));
  // The catalog refreshes frequently, including for unrelated conversations.
  const signature = JSON.stringify(
    bot.threads
      .filter(
        (thread) =>
          thread.botId === bot.id &&
          thread.channel === "desktop" &&
          thread.lastProactiveAt &&
          names.has(thread.title) &&
          /^⏰ 工作提醒 · [a-f0-9]{12}$/.test(thread.title),
      )
      .map(({ sessionId, title, createdAt }) => ({ sessionId, title, createdAt }))
      .sort((a, b) => b.createdAt - a.createdAt),
  );
  useEffect(() => {
    const controller = new AbortController();
    const { signal } = controller;
    const threads: Parameters<typeof readReminder>[1][] = JSON.parse(signature);
    const saved = cache.current;
    const keep = new Set(threads.map((thread) => thread.sessionId));
    for (const id of saved.keys()) if (!keep.has(id)) saved.delete(id);
    const publish = () => setRows(mergeReminders(Array.from(saved.values()).flat()));
    publish();
    setLoading(true);
    setFailed(false);
    async function load() {
      for (const thread of threads) {
        if (signal.aborted) return;
        if (saved.has(thread.sessionId)) continue;
        try {
          const entries = await readReminder(window.prospero, thread, signal);
          if (signal.aborted) return;
          saved.set(thread.sessionId, entries);
        } catch {
          if (signal.aborted) return;
          setFailed(true);
        }
      }
      publish();
      setLoading(false);
    }
    void load();
    return () => controller.abort();
  }, [signature, attempt]);
  return { rows, loading, failed, reload: () => retry((n) => n + 1) };
}

export function ReminderSidebar({
  bot,
  children,
  onView,
}: {
  bot: PublicBot;
  children: ReactNode;
  onView: (id: string) => void;
}) {
  const { t } = useLocale();
  const { rows, loading, failed, reload } = useReminders(bot);
  const dispatch = useDispatchBoard(bot.allowCrossWorkspace);
  const [review, setReview] = useState<{ item: ReminderItem; job: BotWork }>();
  const [reviewError, setReviewError] = useState<string>();
  async function inspect(item: ReminderItem, job: BotWork) {
    if (job.state !== "done") return viewThread(item);
    setReviewError(undefined);
    try {
      const list = await window.prospero.botWork(job.parent, { kind: "list" });
      const match = list.jobs.find((j) => j.id === job.id && j.dispatch?.item === item.id);
      if (!match?.result) throw new Error("Missing result");
      setReview({ item, job: match });
    } catch {
      setFailure(item.id);
    }
  }
  const [editing, setEditing] = useState("");
  const [failure, setFailure] = useState("");
  const pending = useRef(new Set<string>());
  function viewThread(item: ReminderItem) {
    const thread = bot.threads.find((th) => th.sessionId === item.id.split("/")[0]);
    if (thread) onView(thread.id);
  }
  async function send(item: ReminderItem, command: WorkCommand) {
    const parent = item.id.split("/")[0];
    if (!parent || pending.current.has(item.id)) return false;
    pending.current.add(item.id);
    setFailure("");
    try {
      await window.prospero.botWork(parent, command);
      await dispatch.load();
      if (command.kind === "delegate") viewThread(item);
      return true;
    } catch {
      setFailure(item.id);
      await dispatch.load();
      return false;
    } finally {
      pending.current.delete(item.id);
    }
  }
  const [board, setBoard] = useState(true);
  const [done, setDone] = useState(() => readIds(doneStorage));
  const [claimed, setClaimed] = useState(() => readIds(claimedStorage));
  const [unsaved, setUnsaved] = useState(false);
  const [badLink, setBadLink] = useState("");
  const [query, setQuery] = useState("");
  const [closed, setClosed] = useState(new Set(["done", "unclear"]));
  const groupOf = (item: ReminderItem) =>
    done.has(item.id)
      ? "done"
      : claimed.has(item.id)
        ? "mine"
        : item.kind === "waiting" || item.kind === "unclear"
          ? item.kind
          : "mine";
  const mine = rows.filter((row) => groupOf(row) === "mine").length;
  const groups = [
    ["mine", t("待我处理", "My actions")],
    ["waiting", t("等反馈", "Waiting")],
    ["unclear", t("归属待确认", "Unassigned")],
    ["done", t("已完成", "Completed")],
  ] as const;
  const search = query.toLowerCase().trim();
  const dates = useMemo(() => new Intl.DateTimeFormat(undefined, { month: "numeric", day: "numeric" }), []);
  function toggle(item: ReminderItem, claim = false) {
    const next = new Set(claim ? claimed : done);
    if (next.has(item.id)) next.delete(item.id);
    else next.add(item.id);
    if (claim) setClaimed(next);
    else setDone(next);
    try {
      // Only opaque row identifiers. No reminder text or URLs in localStorage.
      localStorage.setItem(claim ? claimedStorage : doneStorage, JSON.stringify([...next]));
      setUnsaved(false);
    } catch {
      setUnsaved(true);
    }
  }
  async function open(item: ReminderItem) {
    if (!item.url) return;
    setBadLink("");
    try {
      if (!(await window.prospero.openExternal(item.url)).ok) setBadLink(item.id);
    } catch {
      setBadLink(item.id);
    }
  }
  return (
    <div className="bot-conv-sidebar reminder-shell">
      {review && (
        <Dialog
          open
          onOpenChange={(open) => {
            if (!open) setReview(undefined);
          }}
        >
          <DialogContent className="sm:max-w-2xl">
            <DialogHeader>
              <DialogTitle>{t("交办结果", "Result")}</DialogTitle>
              <DialogDescription className="break-words">{review.item.text}</DialogDescription>
            </DialogHeader>
            <div className="max-h-[55vh] min-w-0 overflow-auto">
              <MarkdownContent value={review.job.result ?? ""} onError={setReviewError} />
              {reviewError && <p role="alert">{reviewError}</p>}
            </div>
            <DialogFooter>
              <Button
                variant="ghost"
                onClick={() => {
                  setReview(undefined);
                  viewThread(review.item);
                }}
              >
                {t("查看对话", "Open chat")}
              </Button>
              {!done.has(review.item.id) && (
                <Button
                  disabled={dispatch.jobs.get(review.item.id)?.id !== review.job.id}
                  onClick={() => {
                    toggle(review.item);
                    setReview(undefined);
                  }}
                >
                  {t("验收完成", "Accept result")}
                </Button>
              )}
            </DialogFooter>
          </DialogContent>
        </Dialog>
      )}
      <div className="reminder-tabs">
        <button data-slot="bot-control" type="button" aria-pressed={board} onClick={() => setBoard(true)}>
          <ListChecks size={15} />
          {t("待办", "To do")}
          {mine > 0 && <span>{mine}</span>}
        </button>
        <button data-slot="bot-control" type="button" aria-pressed={!board} onClick={() => setBoard(false)}>
          <MessagesSquare size={14} />
          {t("对话", "Chats")}
        </button>
      </div>
      <div className="reminder-chats" hidden={board}>
        {children}
      </div>
      <aside className="reminder-board" hidden={!board} aria-label={t("工作待办", "Work checklist")}>
        <div className="reminder-filter">
          <Search size={14} />
          <input
            data-slot="bot-control"
            type="search"
            value={query}
            placeholder={t("搜索待办", "Search to-dos")}
            aria-label={t("搜索待办", "Search to-dos")}
            onChange={(e) => setQuery(e.target.value)}
          />
          {query && (
            <button
              data-slot="bot-control"
              type="button"
              onClick={() => setQuery("")}
              aria-label={t("清空", "Clear")}
            >
              <X size={14} />
            </button>
          )}
        </div>
        {failed && (
          <button data-slot="bot-control" type="button" className="reminder-hint" onClick={reload}>
            {t("部分提醒未加载，点击重试", "Some reminders failed. Retry")}
          </button>
        )}
        {dispatch.error && (
          <button data-slot="bot-control" type="button" className="reminder-hint" onClick={dispatch.load}>
            {t("交办状态不可用，重试", "Retry loading progress")}
          </button>
        )}
        {unsaved && (
          <p className="reminder-hint" role="alert">
            {t("本次勾选未保存", "Changes could not be saved")}
          </p>
        )}
        <div className="reminder-scroll">
          {loading && (
            <p className="reminder-hint" role="status">
              {t("正在整理提醒…", "Loading reminders…")}
            </p>
          )}
          {!loading && !failed && !rows.length && (
            <p className="reminder-hint">{t("暂无可整理的工作提醒", "No work reminders yet")}</p>
          )}
          {search && !rows.some((row) => row.text.toLowerCase().includes(search)) && (
            <p className="reminder-hint">{t("没有匹配的待办", "No matching items")}</p>
          )}
          {groups.map(([id, label]) => {
            const items = rows.filter((row) => groupOf(row) === id && row.text.toLowerCase().includes(search));
            if (!items.length) return null;
            const expanded = !!search || !closed.has(id);
            return (
              <section key={id} data-group={id}>
                <button
                  data-slot="bot-control"
                  className="reminder-group"
                  type="button"
                  aria-expanded={expanded}
                  disabled={!!search}
                  onClick={() => {
                    const next = new Set(closed);
                    if (expanded) next.add(id);
                    else next.delete(id);
                    setClosed(next);
                  }}
                >
                  <ChevronDown size={14} />
                  {label}
                  <span>{items.length}</span>
                </button>
                {expanded && (
                  <ul>
                    {items.map((item) => {
                      const checked = done.has(item.id);
                      const job = dispatch.jobs.get(item.id);
                      const active =
                        !!job && (occupiesSlot(job.state) || job.state === "queued" || job.state === "paused");
                      const available = id === "mine" && dispatch.options.length > 0 && !dispatch.error;
                      return (
                        <li key={item.id}>
                          <button
                            data-slot="bot-control"
                            type="button"
                            className="reminder-tick"
                            disabled={active}
                            role="checkbox"
                            aria-checked={checked}
                            aria-label={
                              (checked ? t("恢复 ", "Restore ") : t("标为完成 ", "Complete ")) + item.text
                            }
                            title={checked ? t("恢复", "Restore") : t("标为完成", "Complete")}
                            onClick={() => toggle(item)}
                          >
                            {checked && <Check size={12} />}
                          </button>
                          <div>
                            <div className="reminder-title">{item.text}</div>
                            <div className="reminder-meta">
                              <time title={new Date(item.createdAt).toLocaleString()}>
                                {dates.format(item.createdAt)} {t("收到", "received")}
                              </time>
                              {item.kind === "reply" && <span>{t("待回复", "Reply")}</span>}
                              {item.kind === "mention" && <span>{t("会议提及", "Mentioned")}</span>}
                              {item.kind === "unclear" && !checked && !active && (
                                <button data-slot="bot-control" type="button" onClick={() => toggle(item, true)}>
                                  {claimed.has(item.id)
                                    ? t("移回待确认", "Unassign")
                                    : t("加入待办", "Add to list")}
                                </button>
                              )}
                              {available && !active && editing !== item.id && job?.state !== "done" && (
                                <button
                                  type="button"
                                  data-slot="bot-control"
                                  className="dispatch-start"
                                  onClick={() => {
                                    setFailure("");
                                    setEditing(item.id);
                                  }}
                                >
                                  {job ? t("重新交办", "Try again") : t("交给 Bot", "Delegate")}
                                </button>
                              )}
                              {item.url && (
                                <button
                                  className="reminder-link"
                                  data-slot="bot-control"
                                  type="button"
                                  onClick={() => void open(item)}
                                >
                                  {badLink === item.id ? t("重试", "Retry") : t("原文", "Source")}
                                  <ArrowUpRight size={12} />
                                </button>
                              )}
                            </div>
                            {job && (
                              <div className="dispatch-progress">
                                <button
                                  type="button"
                                  data-slot="bot-control"
                                  onClick={() => void inspect(item, job)}
                                >
                                  {job.state === "done"
                                    ? checked
                                      ? t("查看结果", "Result")
                                      : t("查看结果 · 待验收", "Review result")
                                    : job.state === "waiting"
                                      ? t("需要你确认", "Input needed")
                                      : job.state === "failed"
                                        ? t("执行失败", "Failed")
                                        : job.state === "cancelled"
                                          ? t("已停止", "Stopped")
                                          : job.state === "paused"
                                            ? t("已暂停", "Paused")
                                            : job.state === "queued"
                                              ? t("等待处理", "Queued")
                                              : t("处理中", "In progress")}{" "}
                                  ↗
                                </button>
                                {active && (
                                  <button
                                    type="button"
                                    data-slot="bot-control"
                                    onClick={() => void send(item, { kind: "cancel", id: job.id })}
                                  >
                                    {t("停止", "Stop")}
                                  </button>
                                )}
                                {available && job.state === "done" && editing !== item.id && (
                                  <button type="button" data-slot="bot-control" onClick={() => setEditing(item.id)}>
                                    {t("再交办", "Revise")}
                                  </button>
                                )}
                              </div>
                            )}
                            {available && !active && editing === item.id && (
                              <DispatchForm
                                key={item.id}
                                item={item}
                                options={dispatch.options}
                                close={() => setEditing("")}
                                send={(command) => send(item, command)}
                              />
                            )}
                            {failure === item.id && (
                              <p role="alert">
                                {t(
                                  "操作未确认，请核对对话和工作区。",
                                  "Check the chat and workspace before retrying.",
                                )}
                              </p>
                            )}
                          </div>
                        </li>
                      );
                    })}
                  </ul>
                )}
              </section>
            );
          })}
        </div>
        <p className="reminder-foot">{t("来自工作提醒 · 勾选仅在本机生效", "From reminders · Checked locally")}</p>
      </aside>
    </div>
  );
}
