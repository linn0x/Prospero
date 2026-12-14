import { useEffect, useMemo, useState } from "react";
import {
  CheckCircle2,
  ChevronLeft,
  ChevronRight,
  Image as ImageIcon,
  Layers,
  ListChecks,
  MessageSquare,
  Sparkles,
  Target,
} from "lucide-react";
import type {
  SwarmDetail,
  SwarmMember,
  SwarmPost,
  SwarmScreenshot,
} from "../../../shared/types";
import { AgentLogo } from "../AgentLogo";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { useLocale } from "../locale";
import { readSwarmScreenshot } from "./use-swarms";

function screenshotFallbackSrc(path: string): string {
  if (/^(?:https?:|data:|blob:|file:)/i.test(path)) return path;
  return `file://${path.startsWith("/") ? "" : "/"}${path}`;
}

function SwarmResolvedImage({
  swarmId,
  path,
  alt,
  className,
}: {
  swarmId: string;
  path: string;
  alt: string;
  className?: string;
}) {
  const [src, setSrc] = useState(() => screenshotFallbackSrc(path));

  useEffect(() => {
    setSrc(screenshotFallbackSrc(path));
    if (/^(?:https?:|data:|blob:)/i.test(path)) return;
    let cancelled = false;
    void readSwarmScreenshot(path, swarmId).then((dataUrl) => {
      if (!cancelled && dataUrl) setSrc(dataUrl);
    });
    return () => {
      cancelled = true;
    };
  }, [path, swarmId]);

  return <img src={src} alt={alt} className={className} loading="lazy" />;
}

function formatClock(ts: number): string {
  if (!ts) return "";
  try {
    return new Date(ts).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  } catch {
    return "";
  }
}

function threadMembers(
  thread: SwarmDetail["overview"]["threads"][number],
  members: SwarmMember[],
  tasksMap: Record<string, string>,
): SwarmMember[] {
  const haystack = [
    thread.id,
    thread.title,
    thread.goal,
    ...thread.tasks.map((k) => `${k} ${tasksMap[k] ?? ""}`),
  ]
    .join(" ")
    .toLowerCase();
  return members.filter((m) => {
    const name = m.name.toLowerCase();
    const group = m.groupName?.toLowerCase();
    return (
      haystack.includes(name) ||
      (group ? haystack.includes(group) : false)
    );
  });
}

function threadDonePosts(
  thread: SwarmDetail["overview"]["threads"][number],
  relatedMembers: SwarmMember[],
  posts: SwarmPost[],
): SwarmPost[] {
  const memberSet = new Set(relatedMembers.map((m) => m.name));
  const idLower = thread.id.toLowerCase();
  const titleLower = thread.title.toLowerCase();
  return posts
    .filter((p) => p.kind === "done" || p.body.includes("[done]"))
    .filter((p) => {
      if (memberSet.has(p.author)) return true;
      const bodyLower = p.body.toLowerCase();
      return bodyLower.includes(idLower) || (titleLower.length > 2 && bodyLower.includes(titleLower));
    })
    .slice(-3);
}

/** Center Overview pane: Goal Hero, Work Groups (threads), and Screenshot Timeline lightbox. */
export function SwarmOverview({
  detail,
  onSelectMember,
  onSwitchToBoard,
}: {
  detail: SwarmDetail;
  onSelectMember: (name: string) => void;
  onSwitchToBoard: () => void;
}) {
  const { t } = useLocale();
  const { swarm, overview, members, posts, screenshots } = detail;
  const [lightboxIndex, setLightboxIndex] = useState<number | null>(null);

  const allScreenshots = useMemo<SwarmScreenshot[]>(() => {
    const seen = new Set<string>();
    const combined: SwarmScreenshot[] = [];
    for (const shot of screenshots) {
      const key = `${shot.seq}:${shot.path}`;
      if (seen.has(key)) continue;
      seen.add(key);
      combined.push(shot);
    }
    for (const post of posts) {
      for (const shot of post.screenshots) {
        const key = `${post.seq}:${shot.path}`;
        if (seen.has(key)) continue;
        seen.add(key);
        combined.push({
          path: shot.path,
          caption: shot.caption,
          author: post.author,
          seq: post.seq,
          createdAt: post.createdAt,
        });
      }
    }
    return combined;
  }, [posts, screenshots]);

  const activeShot =
    lightboxIndex !== null ? allScreenshots[lightboxIndex] : undefined;

  const isBootstrapping =
    overview.threads.length === 0 && Object.keys(overview.tasks).length === 0;

  return (
    <div className="swarm-overview-scroll" data-testid="swarm-overview">
      <div className="swarm-overview-inner">
        <section className="swarm-goal-hero" data-liquid-glass="panel">
          <div className="swarm-goal-kicker">
            <span className="inline-flex items-center gap-1.5">
              <Target className="size-3.5" />
              {t("SWARM 总览目标", "SWARM GOAL")}
            </span>
            <Badge variant={swarm.status === "active" ? "default" : "secondary"}>
              {swarm.status}
            </Badge>
          </div>

          <h2 className="swarm-goal-title">
            {overview.goalTitle?.trim() || swarm.title}
          </h2>
          <p className="swarm-goal-line">
            {overview.goalLine?.trim() || swarm.goal}
          </p>

          <div className="swarm-goal-stats">
            <span className="swarm-stat-chip">
              <span className="swarm-sidebar-dot" data-state="working" />
              {t(`${swarm.workingCount} 工作中`, `${swarm.workingCount} working`)}
            </span>
            <span className="swarm-stat-chip">
              <span className="swarm-sidebar-dot" data-state="waiting" />
              {t(`${swarm.waitingCount} 等待中`, `${swarm.waitingCount} waiting`)}
            </span>
            <span className="swarm-stat-chip">
              {t(`${swarm.memberCount} 成员`, `${swarm.memberCount} members`)}
            </span>
            <span className="swarm-stat-chip">
              {t(`${swarm.postCount} 条消息`, `${swarm.postCount} posts`)}
            </span>
          </div>
        </section>

        {isBootstrapping ? (
          <section className="swarm-bootstrap-card" data-testid="swarm-bootstrap-state">
            <div className="flex items-center gap-2 text-sm font-semibold text-foreground">
              <Sparkles className="size-4 text-primary" />
              {t("Coordinator 正在拆解工作流", "Coordinator is bootstrapping the swarm")}
            </div>
            <p className="text-xs leading-relaxed text-muted-foreground">
              {t(
                "尚未生成结构化的工作组（Work Groups）与任务映射。Coordinator 发布 overview_set 后，这里会自动呈现各小组分工、成员状态与 [done] 里程碑。",
                "No structured work groups yet. Once the coordinator publishes an overview plan, task threads, member assignments, and [done] summaries will appear here.",
              )}
            </p>
            <div className="flex flex-wrap gap-2 pt-1">
              <Button variant="secondary" size="xs" onClick={onSwitchToBoard}>
                <MessageSquare data-icon="inline-start" />
                {t("查看留言板", "Open Message Board")}
              </Button>
              <Button variant="outline" size="xs" onClick={() => onSelectMember("coordinator")}>
                {t("检查 Coordinator 会话", "Inspect Coordinator")}
              </Button>
            </div>
          </section>
        ) : (
          <section className="grid gap-3">
            <div className="swarm-section-heading">
              <h3>
                <Layers className="size-4 text-primary" />
                {t("工作组与分工", "Work Groups")}
                <Badge variant="secondary" className="h-4.5 px-1.5 text-[10px]">
                  {overview.threads.length}
                </Badge>
              </h3>
            </div>

            <div className="swarm-threads-grid">
              {overview.threads.map((thread) => {
                const related = threadMembers(thread, members, overview.tasks);
                const doneSummaries = threadDonePosts(thread, related, posts);

                return (
                  <article
                    key={thread.id}
                    className="swarm-thread-card"
                    data-liquid-glass="panel"
                    data-testid={`swarm-thread-${thread.id}`}
                  >
                    <div className="flex items-start justify-between gap-2">
                      <h4 className="m-0 text-sm font-semibold text-foreground">
                        {thread.title}
                      </h4>
                      <span className="rounded bg-muted px-1.5 py-0.5 font-mono text-[10px] text-muted-foreground">
                        {thread.id}
                      </span>
                    </div>
                    {thread.goal && (
                      <p className="swarm-thread-goal">{thread.goal}</p>
                    )}

                    {related.length > 0 && (
                      <div className="swarm-thread-members">
                        {related.map((member) => (
                          <button
                            key={member.name}
                            type="button"
                            className="inline-flex items-center gap-1.5 rounded-full border border-border bg-muted/50 px-2 py-0.5 text-[11px] hover:border-primary/40"
                            onClick={() => onSelectMember(member.name)}
                          >
                            <span className="swarm-member-dot" data-state={member.state} />
                            <AgentLogo agent={member.agent} size={11} decorative />
                            <span>@{member.name}</span>
                          </button>
                        ))}
                      </div>
                    )}

                    {thread.tasks.length > 0 && (
                      <ul className="swarm-thread-tasks">
                        {thread.tasks.map((taskKey) => (
                          <li key={taskKey} className="swarm-thread-task">
                            <ListChecks className="mt-0.5 size-3.5 shrink-0 text-primary" />
                            <span>{overview.tasks[taskKey] ?? taskKey}</span>
                          </li>
                        ))}
                      </ul>
                    )}

                    {doneSummaries.length > 0 && (
                      <div className="swarm-thread-done-box">
                        {doneSummaries.map((post) => (
                          <div key={post.seq} className="flex items-start gap-1.5">
                            <CheckCircle2 className="mt-0.5 size-3.5 shrink-0 text-success" />
                            <div className="min-w-0">
                              <strong className="font-medium">@{post.author}</strong>{" "}
                              <span className="text-muted-foreground">#{post.seq}:</span>{" "}
                              <span>{post.body.replace(/^@\S+\s+\[done\]\s*/i, "")}</span>
                            </div>
                          </div>
                        ))}
                      </div>
                    )}
                  </article>
                );
              })}
            </div>
          </section>
        )}

        <section className="grid gap-3">
          <div className="swarm-section-heading">
            <h3>
              <ImageIcon className="size-4 text-primary" />
              {t("视觉验收时间线", "Screenshot Timeline")}
              <Badge variant="secondary" className="h-4.5 px-1.5 text-[10px]">
                {allScreenshots.length}
              </Badge>
            </h3>
          </div>

          {allScreenshots.length === 0 ? (
            <div className="rounded-xl border border-dashed border-border bg-card/50 p-5 text-center text-xs text-muted-foreground">
              {t(
                "成员在留言板发布 Screenshot: <path> | <caption> 后，这里会按时间线展示缩略图。",
                "Screenshots posted via Screenshot: <path> | <caption> will appear here.",
              )}
            </div>
          ) : (
            <div className="swarm-screenshots-grid">
              {allScreenshots.map((shot, idx) => (
                <button
                  key={`${shot.seq}-${shot.path}`}
                  type="button"
                  className="swarm-screenshot-card"
                  onClick={() => setLightboxIndex(idx)}
                >
                  <SwarmResolvedImage
                    swarmId={swarm.id}
                    path={shot.path}
                    alt={shot.caption || shot.path}
                    className="swarm-screenshot-thumb"
                  />
                  <div className="swarm-screenshot-caption">
                    <span className="line-clamp-2 text-xs font-medium text-foreground">
                      {shot.caption || shot.path.split(/[\\/]/).at(-1)}
                    </span>
                    <div className="flex items-center justify-between gap-2 text-[10.5px] text-muted-foreground">
                      <span>@{shot.author} · #{shot.seq}</span>
                      <span>{formatClock(shot.createdAt)}</span>
                    </div>
                  </div>
                </button>
              ))}
            </div>
          )}
        </section>
      </div>

      <Dialog
        open={Boolean(activeShot)}
        onOpenChange={(next) => {
          if (!next) setLightboxIndex(null);
        }}
      >
        <DialogContent className="sm:max-w-3xl">
          {activeShot && (
            <>
              <DialogHeader>
                <DialogTitle>{activeShot.caption || activeShot.path}</DialogTitle>
                <DialogDescription>
                  @{activeShot.author} · #{activeShot.seq} · {formatClock(activeShot.createdAt)}
                </DialogDescription>
              </DialogHeader>
              <div className="flex items-center justify-center">
                <SwarmResolvedImage
                  swarmId={swarm.id}
                  path={activeShot.path}
                  alt={activeShot.caption}
                  className="swarm-lightbox-img"
                />
              </div>
              {allScreenshots.length > 1 && (
                <div className="flex items-center justify-between pt-1">
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() =>
                      setLightboxIndex((i) =>
                        i === null
                          ? 0
                          : (i - 1 + allScreenshots.length) % allScreenshots.length,
                      )
                    }
                  >
                    <ChevronLeft data-icon="inline-start" />
                    {t("上一张", "Previous")}
                  </Button>
                  <span className="text-xs text-muted-foreground">
                    {(lightboxIndex ?? 0) + 1} / {allScreenshots.length}
                  </span>
                  <Button
                    variant="outline"
                    size="sm"
                    onClick={() =>
                      setLightboxIndex((i) =>
                        i === null ? 0 : (i + 1) % allScreenshots.length,
                      )
                    }
                  >
                    {t("下一张", "Next")}
                    <ChevronRight data-icon="inline-end" />
                  </Button>
                </div>
              )}
            </>
          )}
        </DialogContent>
      </Dialog>
    </div>
  );
}
