export type Deliverable = "analysis" | "draft" | "code";
export type Destination = { project: string; workspace: string; hints: string[] };
export type Dispatch = {
  item: string;
  project: string;
  workspace: string;
  deliverable: Deliverable;
  summary: string;
  instruction: string;
};

// Ranking is a local preview, never an authorization. An ambiguous project must
// be selected explicitly. Prefer specific aliases over broad project names.
export function recommend(text: string, options: Destination[]) {
  const normalize = (s: string) => s.toLowerCase().replace(/[\s_-]+/g, "");
  const lower = normalize(text);
  const scores = options.map((option) =>
    Math.max(
      0,
      ...[option.project, ...option.hints]
        .filter((h) => normalize(h).length >= 2 && lower.includes(normalize(h)))
        .map((h) => normalize(h).length),
    ),
  );
  const best = Math.max(0, ...scores);
  return best && scores.indexOf(best) === scores.lastIndexOf(best) ? scores.indexOf(best) : -1;
}

export function suggestOutput(text: string): Deliverable {
  return /周报|简报|草稿|纪要|撰写|写一|拟写|拟定|报告|文案|答辩|材料|邮件|回复/.test(text) ? "draft" : "analysis";
}

export const outputLabel = { analysis: "分析", draft: "写材料", code: "改代码并测试" };
