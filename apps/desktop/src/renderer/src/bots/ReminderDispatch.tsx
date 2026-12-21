import { useCallback, useEffect, useRef, useState } from "react";
import { ArrowRight, X } from "lucide-react";
import type { BotWork, WorkCommand, WorkView } from "../../../shared/bot-work";
import { recommend, suggestOutput, type Deliverable, type Destination } from "../../../shared/reminder-dispatch";
import { useLocale } from "../locale";
import type { ReminderItem } from "./reminder-items";

export function useDispatchBoard(crossWorkspace: boolean) {
  const [view, setView] = useState<WorkView>({ jobs: [], limit: 0 });
  const [error, setError] = useState(false);
  const revision = useRef(0);
  const load = useCallback(async () => {
    const token = ++revision.current;
    try {
      const next = await window.prospero.botWork("master", { kind: "reminders" });
      if (token === revision.current) {
        setView(next);
        setError(false);
      }
    } catch {
      if (token === revision.current) setError(true);
    }
  }, []);
  useEffect(() => {
    if (!window.prospero?.botWork) return;
    void load();
    const unsubscribe = window.prospero.onBotWorkChanged(() => void load());
    return () => {
      revision.current++;
      unsubscribe();
    };
  }, [load]);
  const jobs = new Map<string, BotWork>();
  for (const job of view.jobs) if (job.dispatch) jobs.set(job.dispatch.item, job);
  return { jobs, load, error, options: view.destinations?.filter((c) => !c.workspace || crossWorkspace) ?? [] };
}

function folder(path: string) {
  return path.split(/[\\/]/).pop() ?? path;
}

export function DispatchForm({
  item,
  options,
  close,
  send,
}: {
  item: ReminderItem;
  options: Destination[];
  close: () => void;
  send: (command: WorkCommand) => Promise<boolean>;
}) {
  const { t } = useLocale();

  const [selected, setSelected] = useState<Destination>();
  const [mode, setMode] = useState<Deliverable>(() => suggestOutput(item.text));
  const [instructions, setInstructions] = useState<Partial<Record<Deliverable, string>>>({});
  const [pending, setPending] = useState(false);
  const instruction =
    instructions[mode] ??
    (mode === "analysis"
      ? t(
          "核实进展，列出结论、依据和待确认项。",
          "Verify progress and report findings, evidence and open questions.",
        )
      : mode === "draft"
        ? t(
            "根据已有资料写出可直接使用的完整草稿，标出待核实内容。",
            "Produce a complete draft and flag unverified details.",
          )
        : "");
  const recommended = recommend(item.text + " " + (instructions[mode] ?? ""), options);
  const index = selected
    ? options.findIndex((o) => o.workspace === selected.workspace && o.project === selected.project)
    : recommended;
  const target = options[index];
  const disabled = pending || !target || !instruction.trim() || (mode === "code" && !target.workspace);
  return (
    <form
      className="reminder-dispatch"
      onSubmit={async (e) => {
        e.preventDefault();
        if (disabled || !target) return;
        setPending(true);
        const ok = await send({
          kind: "delegate",
          dispatch: {
            item: item.id,
            summary: item.text,
            project: target.project,
            workspace: target.workspace,
            deliverable: mode,
            instruction: instruction.trim(),
          },
        });
        setPending(false);
        if (ok) close();
      }}
    >
      <div className="dispatch-heading">
        <strong>{t("交给 Bot", "Delegate")}</strong>
        <button type="button" data-slot="bot-control" onClick={close} aria-label={t("关闭", "Close")}>
          <X size={15} />
        </button>
      </div>
      <label>
        {t("项目与工作区", "Project and workspace")}
        <select
          data-slot="bot-control"
          value={index}
          onChange={(e) => setSelected(options[Number(e.target.value)])}
        >
          <option value={-1} disabled>
            {t("请选择执行位置", "Choose a destination")}
          </option>
          {options.map((c, i) => (
            <option key={c.project + "|" + c.workspace} value={i}>
              {i === recommended ? t("推荐 · ", "Suggested · ") : ""}
              {[c.project, folder(c.workspace)].filter((x, n, a) => x && a.indexOf(x) === n).join(" / ") ||
                t("临时会话", "Temporary session")}
            </option>
          ))}
        </select>
      </label>
      {target?.project && <p>Basic Memory · {target.project}</p>}
      {target && <p>{target.workspace || t("独立临时目录", "Isolated folder")}</p>}
      <div className="dispatch-modes">
        {(["analysis", "draft", "code"] as const).map((key, i) => (
          <button
            key={key}
            data-slot="bot-control"
            type="button"
            aria-pressed={mode === key}
            onClick={() => setMode(key)}
          >
            {[t("分析", "Analyze"), t("写材料", "Draft"), t("改代码", "Code")][i]}
          </button>
        ))}
      </div>
      <textarea
        data-slot="bot-control"
        aria-label={t("交付要求", "Instructions")}
        placeholder={t("写明要改什么、如何测试", "Describe the change and tests")}
        maxLength={2000}
        rows={3}
        value={instruction}
        onChange={(e) => setInstructions({ ...instructions, [mode]: e.target.value })}
      />
      <p>
        {mode === "code"
          ? target?.workspace
            ? t("允许本地改动和测试，不提交或推送。", "Local edits and tests. No commits or pushes.")
            : t("改代码请先选择本机目录。", "Select a local folder for code changes.")
          : t("只读核对，结果留在对话里。", "Read-only. Results stay in chat.")}
      </p>
      <button data-slot="bot-control" className="dispatch-confirm" type="submit" disabled={disabled}>
        {t("确认执行", "Confirm and run")}
        <ArrowRight size={14} />
      </button>
    </form>
  );
}
