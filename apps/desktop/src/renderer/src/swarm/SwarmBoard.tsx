import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactNode,
} from "react";
import {
  AtSign,
  CheckCircle2,
  Cpu,
  Hash,
  MessageSquarePlus,
  Send,
  Sparkles,
  UserRound,
} from "lucide-react";
import type {
  SwarmChannel,
  SwarmDetail,
  SwarmMember,
  SwarmPost,
} from "../../../shared/types";
import { AgentLogo } from "../AgentLogo";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Spinner } from "@/components/ui/spinner";
import { useLocale } from "../locale";
import { displayError } from "../state";
import { readSwarmScreenshot } from "./use-swarms";

export type MentionCandidate = {
  id: string;
  insertText: string;
  label: string;
  detail: string;
  kind: "all" | "member" | "channel";
  agent?: string;
  state?: SwarmMember["state"];
};

export function findActiveMentionQuery(
  value: string,
  cursorIndex: number,
): { start: number; query: string } | null {
  const before = value.slice(0, cursorIndex);
  const match = before.match(/(?:^|\s)@(#?[a-zA-Z0-9_-]*)$/);
  if (!match) return null;
  const full = match[0];
  const atOffset = full.lastIndexOf("@");
  const start = before.length - (full.length - atOffset);
  return { start, query: match[1] ?? "" };
}

export function buildMentionCandidates(
  members: SwarmMember[],
  channels: SwarmChannel[],
  query: string,
): MentionCandidate[] {
  const q = query.trim().toLowerCase();
  const candidates: MentionCandidate[] = [
    {
      id: "all",
      insertText: "@all ",
      label: "@all",
      detail: "Broadcast to all members",
      kind: "all",
    },
    ...members
      .filter((m) => m.state !== "killed")
      .map((m) => ({
        id: `member:${m.name}`,
        insertText: `@${m.name} `,
        label: `@${m.name}`,
        detail: `${m.role} · ${m.state}`,
        kind: "member" as const,
        agent: m.agent,
        state: m.state,
      })),
    ...channels
      .filter((c) => !c.archived)
      .map((c) => ({
        id: `channel:${c.name}`,
        insertText: `@#${c.name} `,
        label: `@#${c.name}`,
        detail: c.topic || "Channel",
        kind: "channel" as const,
      })),
  ];

  if (!q) return candidates;
  return candidates.filter((c) => {
    const token = c.label.slice(1).toLowerCase();
    return token.includes(q);
  });
}

function formatClock(ts: number): string {
  if (!ts) return "";
  try {
    return new Date(ts).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
  } catch {
    return "";
  }
}

function fallbackShotUrl(path: string): string {
  if (/^(?:https?:|data:|blob:|file:)/i.test(path)) return path;
  return `file://${path.startsWith("/") ? "" : "/"}${path}`;
}

function BoardScreenshotThumb({
  swarmId,
  path,
  caption,
  onClick,
}: {
  swarmId: string;
  path: string;
  caption: string;
  onClick: () => void;
}) {
  const [src, setSrc] = useState(() => fallbackShotUrl(path));

  useEffect(() => {
    setSrc(fallbackShotUrl(path));
    if (/^(?:https?:|data:|blob:)/i.test(path)) return;
    let cancelled = false;
    void readSwarmScreenshot(path, swarmId).then((dataUrl) => {
      if (!cancelled && dataUrl) setSrc(dataUrl);
    });
    return () => {
      cancelled = true;
    };
  }, [path, swarmId]);

  return (
    <button type="button" className="swarm-post-shot-btn" onClick={onClick}>
      <img src={src} alt={caption || path} loading="lazy" />
      {caption && (
        <span className="truncate px-2 py-1 text-[11px] text-muted-foreground">
          {caption}
        </span>
      )}
    </button>
  );
}

function renderPostBody(
  body: string,
  onSelectMember: (name: string) => void,
  onSelectChannel: (channel: string) => void,
): ReactNode[] {
  const parts: ReactNode[] = [];
  const regex = /(@#[a-zA-Z0-9_-]+|@[a-zA-Z0-9_-]+)/g;
  let lastIndex = 0;
  let match: RegExpExecArray | null;
  let idx = 0;

  while ((match = regex.exec(body)) !== null) {
    if (match.index > lastIndex) {
      parts.push(body.slice(lastIndex, match.index));
    }
    const token = match[0];
    if (token.startsWith("@#")) {
      const channelName = token.slice(2);
      parts.push(
        <button
          key={`tok-${idx++}`}
          type="button"
          className="swarm-mention-chip"
          data-kind="channel"
          onClick={() => onSelectChannel(channelName)}
        >
          {token}
        </button>,
      );
    } else if (token === "@all") {
      parts.push(
        <span key={`tok-${idx++}`} className="swarm-mention-chip" data-kind="all">
          {token}
        </span>,
      );
    } else {
      const memberName = token.slice(1);
      parts.push(
        <button
          key={`tok-${idx++}`}
          type="button"
          className="swarm-mention-chip"
          data-kind="member"
          onClick={() => onSelectMember(memberName)}
        >
          {token}
        </button>,
      );
    }
    lastIndex = match.index + token.length;
  }

  if (lastIndex < body.length) {
    parts.push(body.slice(lastIndex));
  }
  return parts;
}

/** Center Message Board pane with conditional channel pills, flat post feed, and @mention autocomplete composer. */
export function SwarmBoard({
  detail,
  compact = false,
  selectedChannel,
  onSelectChannel,
  onPostMessage,
  onCreateChannel,
  onSelectMember,
}: {
  detail: SwarmDetail;
  compact?: boolean | undefined;
  selectedChannel: string;
  onSelectChannel: (channel: string) => void;
  onPostMessage: (input: { channel?: string; text: string }) => Promise<void>;
  onCreateChannel: (input: { channel: string; topic?: string }) => Promise<void>;
  onSelectMember: (name: string) => void;
}) {
  const { t } = useLocale();
  const [draft, setDraft] = useState("");
  const [cursorPos, setCursorPos] = useState(0);
  const [activeMentionIndex, setActiveMentionIndex] = useState(0);
  const [mentionDismissed, setMentionDismissed] = useState(false);
  const [sending, setSending] = useState(false);
  const [postError, setPostError] = useState<string | undefined>(undefined);
  const [channelDialogOpen, setChannelDialogOpen] = useState(false);
  const [lightboxShot, setLightboxShot] = useState<
    { path: string; caption: string; author: string; seq: number } | undefined
  >(undefined);
  const [lightboxSrc, setLightboxSrc] = useState<string | undefined>(undefined);

  const textareaRef = useRef<HTMLTextAreaElement>(null);
  const feedRef = useRef<HTMLDivElement>(null);

  const memberByName = useMemo(() => {
    const map = new Map<string, SwarmMember>();
    for (const m of detail.members) map.set(m.name, m);
    return map;
  }, [detail.members]);

  const channelsList = useMemo(() => {
    const map = new Map<string, SwarmChannel>();
    map.set("main", {
      swarmId: detail.swarm.id,
      name: "main",
      topic: t("主消息板", "Main swarm board"),
      createdBy: "system",
      archived: false,
      subscriberCount: detail.members.filter((m) => m.state !== "killed").length,
      createdAt: detail.swarm.createdAt,
    });
    for (const ch of detail.channels) {
      if (!ch.archived) map.set(ch.name, ch);
    }
    return [...map.values()];
  }, [detail.channels, detail.members, detail.swarm.createdAt, detail.swarm.id, t]);

  const visiblePosts = useMemo(() => {
    if (selectedChannel === "all") return detail.posts;
    return detail.posts.filter((p) => p.channel === selectedChannel);
  }, [detail.posts, selectedChannel]);

  useEffect(() => {
    const el = feedRef.current;
    if (!el) return;
    el.scrollTop = el.scrollHeight;
  }, [visiblePosts.length, selectedChannel]);

  useEffect(() => {
    if (!lightboxShot) {
      setLightboxSrc(undefined);
      return;
    }
    setLightboxSrc(fallbackShotUrl(lightboxShot.path));
    if (/^(?:https?:|data:|blob:)/i.test(lightboxShot.path)) return;
    let cancelled = false;
    void readSwarmScreenshot(lightboxShot.path, detail.swarm.id).then((url) => {
      if (!cancelled && url) setLightboxSrc(url);
    });
    return () => {
      cancelled = true;
    };
  }, [detail.swarm.id, lightboxShot]);

  const activeMention = useMemo(() => {
    if (mentionDismissed) return null;
    return findActiveMentionQuery(draft, cursorPos);
  }, [cursorPos, draft, mentionDismissed]);

  const mentionCandidates = useMemo(() => {
    if (!activeMention) return [];
    return buildMentionCandidates(detail.members, channelsList, activeMention.query);
  }, [activeMention, channelsList, detail.members]);

  useEffect(() => {
    setActiveMentionIndex(0);
  }, [activeMention?.query]);

  const applyMentionCandidate = (candidate: MentionCandidate): void => {
    if (!activeMention) return;
    const before = draft.slice(0, activeMention.start);
    const after = draft.slice(cursorPos);
    const nextDraft = `${before}${candidate.insertText}${after}`;
    const nextCaret = before.length + candidate.insertText.length;
    setDraft(nextDraft);
    setCursorPos(nextCaret);
    setMentionDismissed(false);
    window.requestAnimationFrame(() => {
      const el = textareaRef.current;
      if (!el) return;
      el.focus();
      el.setSelectionRange(nextCaret, nextCaret);
    });
  };

  const targetChannel = selectedChannel === "all" ? "main" : selectedChannel;

  const submitPost = async (): Promise<void> => {
    const trimmed = draft.trim();
    if (!trimmed || sending) return;
    setSending(true);
    setPostError(undefined);
    try {
      await onPostMessage({
        channel: targetChannel,
        text: trimmed,
      });
      setDraft("");
      setCursorPos(0);
    } catch (err) {
      setPostError(displayError(err));
    } finally {
      setSending(false);
    }
  };

  const onComposerKeyDown = (event: ReactKeyboardEvent<HTMLTextAreaElement>): void => {
    if (event.nativeEvent.isComposing) return;

    if (mentionCandidates.length > 0 && activeMention) {
      if (event.key === "ArrowDown") {
        event.preventDefault();
        setActiveMentionIndex((i) => (i + 1) % mentionCandidates.length);
        return;
      }
      if (event.key === "ArrowUp") {
        event.preventDefault();
        setActiveMentionIndex(
          (i) => (i - 1 + mentionCandidates.length) % mentionCandidates.length,
        );
        return;
      }
      if (event.key === "Enter" || event.key === "Tab") {
        if (!event.metaKey && !event.ctrlKey) {
          event.preventDefault();
          const candidate = mentionCandidates[activeMentionIndex];
          if (candidate) applyMentionCandidate(candidate);
          return;
        }
      }
      if (event.key === "Escape") {
        event.preventDefault();
        setMentionDismissed(true);
        return;
      }
    }

    if (event.key === "Enter" && (event.metaKey || event.ctrlKey)) {
      event.preventDefault();
      void submitPost();
    }
  };

  const renderPostKindBadge = (post: SwarmPost) => {
    switch (post.kind) {
      case "brief":
        return (
          <Badge variant="default" className="h-4.5 px-1.5 text-[10px]">
            brief
          </Badge>
        );
      case "done":
        return (
          <Badge
            variant="secondary"
            className="h-4.5 bg-success/15 px-1.5 text-[10px] text-success"
          >
            <CheckCircle2 className="size-3" />
            done
          </Badge>
        );
      case "model_switch":
        return (
          <Badge variant="outline" className="h-4.5 px-1.5 text-[10px]">
            <Cpu className="size-3" />
            model
          </Badge>
        );
      case "system":
        return (
          <Badge variant="outline" className="h-4.5 px-1.5 text-[10px]">
            system
          </Badge>
        );
      default:
        return null;
    }
  };

  const showChannelBar = channelsList.length > 1;

  return (
    <div
      className="swarm-board-shell"
      data-compact={compact ? "true" : "false"}
      data-testid="swarm-board"
    >
      {showChannelBar && (
        <div
          className="swarm-channel-bar"
          role="tablist"
          aria-label={t("频道筛选", "Channels")}
          data-testid="swarm-channel-bar"
        >
          <button
            type="button"
            role="tab"
            aria-selected={selectedChannel === "all"}
            data-active={selectedChannel === "all" ? "true" : "false"}
            className="swarm-channel-pill"
            onClick={() => onSelectChannel("all")}
          >
            <span>{t("全部", "All")}</span>
            <span className="text-[10px] opacity-70">{detail.posts.length}</span>
          </button>

          {channelsList.map((ch) => (
            <button
              key={ch.name}
              type="button"
              role="tab"
              aria-selected={selectedChannel === ch.name}
              data-active={selectedChannel === ch.name ? "true" : "false"}
              className="swarm-channel-pill"
              title={ch.topic || `#${ch.name}`}
              onClick={() => onSelectChannel(ch.name)}
            >
              <Hash className="size-3" />
              <span>{ch.name}</span>
              {ch.subscriberCount > 0 && (
                <span className="text-[10px] opacity-70">{ch.subscriberCount}</span>
              )}
            </button>
          ))}

          <Button
            variant="ghost"
            size="xs"
            className="ml-auto shrink-0"
            onClick={() => setChannelDialogOpen(true)}
          >
            <MessageSquarePlus className="size-3.5" />
            {t("新建频道", "+ Channel")}
          </Button>
        </div>
      )}

      <div ref={feedRef} className="swarm-board-feed" data-testid="swarm-board-feed">
        {visiblePosts.length === 0 ? (
          <div className="flex flex-1 flex-col items-center justify-center gap-2 py-12 text-center text-xs text-muted-foreground">
            <Sparkles className="size-5 text-primary/70" />
            <p className="m-0">
              {t(
                `频道 #${targetChannel} 暂无消息。使用 @成员 唤醒对应 Agent 开始协作。`,
                `No posts in #${targetChannel} yet. Mention @member to wake an agent.`,
              )}
            </p>
          </div>
        ) : (
          visiblePosts.map((post) => {
            const authorMember = memberByName.get(post.author);
            return (
              <article
                key={post.seq}
                className="swarm-post"
                data-kind={post.kind}
                data-testid={`swarm-post-${post.seq}`}
              >
                <header className="swarm-post-header">
                  <span className="swarm-post-seq">#{post.seq}</span>
                  <button
                    type="button"
                    className="swarm-post-author"
                    onClick={() => {
                      if (authorMember) onSelectMember(authorMember.name);
                    }}
                  >
                    {authorMember ? (
                      <AgentLogo agent={authorMember.agent} size={13} decorative />
                    ) : (
                      <UserRound className="size-3.5 text-muted-foreground" />
                    )}
                    <span>@{post.author}</span>
                  </button>
                  {renderPostKindBadge(post)}
                  {selectedChannel === "all" && channelsList.length > 1 && (
                    <span className="rounded bg-muted px-1.5 py-0.5 text-[10px] text-muted-foreground">
                      #{post.channel}
                    </span>
                  )}
                  <span className="ml-auto text-[11px] text-muted-foreground">
                    {formatClock(post.createdAt)}
                  </span>
                </header>

                <div className="swarm-post-body">
                  {renderPostBody(post.body, onSelectMember, onSelectChannel)}
                </div>

                {post.screenshots.length > 0 && (
                  <div className="swarm-post-screenshots">
                    {post.screenshots.map((shot) => (
                      <BoardScreenshotThumb
                        key={`${post.seq}-${shot.path}`}
                        swarmId={detail.swarm.id}
                        path={shot.path}
                        caption={shot.caption}
                        onClick={() =>
                          setLightboxShot({
                            path: shot.path,
                            caption: shot.caption,
                            author: post.author,
                            seq: post.seq,
                          })
                        }
                      />
                    ))}
                  </div>
                )}
              </article>
            );
          })
        )}
      </div>

      <div className="swarm-composer-wrap">
        {mentionCandidates.length > 0 && activeMention && (
          <div
            className="swarm-mention-menu"
            role="listbox"
            aria-label={t("提及建议", "Mention suggestions")}
            data-testid="swarm-mention-menu"
          >
            {mentionCandidates.map((candidate, index) => (
              <button
                key={candidate.id}
                type="button"
                role="option"
                aria-selected={index === activeMentionIndex}
                data-active={index === activeMentionIndex ? "true" : "false"}
                className="swarm-mention-item"
                onMouseDown={(e) => {
                  e.preventDefault();
                  applyMentionCandidate(candidate);
                }}
              >
                <span className="flex items-center gap-2 font-medium">
                  {candidate.agent ? (
                    <AgentLogo agent={candidate.agent} size={13} decorative />
                  ) : candidate.kind === "channel" ? (
                    <Hash className="size-3.5 text-muted-foreground" />
                  ) : (
                    <AtSign className="size-3.5 text-warning" />
                  )}
                  <span>{candidate.label}</span>
                </span>
                <span className="truncate text-xs text-muted-foreground">
                  {candidate.detail}
                </span>
              </button>
            ))}
          </div>
        )}

        <div className="swarm-composer">
          <textarea
            ref={textareaRef}
            className="swarm-composer-textarea"
            aria-label={t("发送 Swarm 消息", "Post to swarm board")}
            placeholder={t(
              `向 #${targetChannel} 发送消息… 输入 @ 可提及成员或频道（Cmd/Ctrl + Enter 发送）`,
              `Message #${targetChannel}… Type @ to mention members or channels (Cmd/Ctrl + Enter to send)`,
            )}
            value={draft}
            disabled={sending}
            onChange={(e) => {
              setDraft(e.target.value);
              setCursorPos(e.target.selectionStart ?? e.target.value.length);
              setMentionDismissed(false);
            }}
            onClick={(e) => {
              setCursorPos(e.currentTarget.selectionStart ?? draft.length);
            }}
            onKeyUp={(e) => {
              setCursorPos(e.currentTarget.selectionStart ?? draft.length);
            }}
            onKeyDown={onComposerKeyDown}
          />
          {postError && (
            <p className="m-0 text-xs text-destructive" role="alert">
              {postError}
            </p>
          )}
          <div className="swarm-composer-footer">
            <div className="flex items-center gap-1.5 text-xs text-muted-foreground">
              {channelsList.length > 1 && (
                <span className="inline-flex items-center gap-1 rounded-full bg-muted px-2 py-0.5 font-mono text-[11px]">
                  #{targetChannel}
                </span>
              )}
              <button
                type="button"
                className="inline-flex items-center gap-1 rounded px-1.5 py-0.5 text-[11px] hover:bg-muted"
                onClick={() => {
                  const pos = textareaRef.current?.selectionStart ?? draft.length;
                  const prefix = pos > 0 && !/\s$/.test(draft.slice(0, pos)) ? " @" : "@";
                  const next = `${draft.slice(0, pos)}${prefix}${draft.slice(pos)}`;
                  const nextPos = pos + prefix.length;
                  setDraft(next);
                  setCursorPos(nextPos);
                  setMentionDismissed(false);
                  window.requestAnimationFrame(() => {
                    textareaRef.current?.focus();
                    textareaRef.current?.setSelectionRange(nextPos, nextPos);
                  });
                }}
              >
                <AtSign className="size-3" />
                {t("提及", "Mention")}
              </button>
              <button
                type="button"
                className="inline-flex items-center gap-1 rounded px-1.5 py-0.5 text-[11px] hover:bg-muted"
                onClick={() => setChannelDialogOpen(true)}
              >
                <MessageSquarePlus className="size-3" />
                {t("频道", "Channel")}
              </button>
            </div>
            <Button
              size="xs"
              disabled={sending || !draft.trim()}
              onClick={() => void submitPost()}
            >
              {sending ? <Spinner data-icon="inline-start" /> : <Send data-icon="inline-start" />}
              {t("发送", "Post")}
            </Button>
          </div>
        </div>
      </div>

      <CreateChannelDialog
        open={channelDialogOpen}
        onOpenChange={setChannelDialogOpen}
        onCreate={async (input) => {
          await onCreateChannel(input);
          setChannelDialogOpen(false);
          onSelectChannel(input.channel);
        }}
      />

      <Dialog
        open={Boolean(lightboxShot)}
        onOpenChange={(next) => {
          if (!next) setLightboxShot(undefined);
        }}
      >
        <DialogContent className="sm:max-w-3xl">
          {lightboxShot && (
            <>
              <DialogHeader>
                <DialogTitle>{lightboxShot.caption || lightboxShot.path}</DialogTitle>
                <DialogDescription>
                  @{lightboxShot.author} · #{lightboxShot.seq}
                </DialogDescription>
              </DialogHeader>
              {lightboxSrc && (
                <div className="flex justify-center">
                  <img
                    src={lightboxSrc}
                    alt={lightboxShot.caption}
                    className="swarm-lightbox-img"
                  />
                </div>
              )}
            </>
          )}
        </DialogContent>
      </Dialog>
    </div>
  );
}

function CreateChannelDialog({
  open,
  onOpenChange,
  onCreate,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onCreate: (input: { channel: string; topic?: string }) => Promise<void>;
}) {
  const { t } = useLocale();
  const [name, setName] = useState("");
  const [topic, setTopic] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | undefined>(undefined);

  const sanitized = name
    .trim()
    .toLowerCase()
    .replace(/^#/, "")
    .replace(/[^a-z0-9_-]+/g, "-")
    .replace(/^-+|-+$/g, "");

  const submit = async (): Promise<void> => {
    if (!sanitized || busy) return;
    setBusy(true);
    setError(undefined);
    try {
      await onCreate({
        channel: sanitized,
        ...(topic.trim() ? { topic: topic.trim() } : {}),
      });
      setName("");
      setTopic("");
    } catch (err) {
      setError(displayError(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <Dialog open={open} onOpenChange={(next) => { if (!busy) onOpenChange(next); }}>
      <DialogContent className="sm:max-w-sm">
        <DialogHeader>
          <DialogTitle>{t("创建 Swarm 频道", "Create Swarm Channel")}</DialogTitle>
          <DialogDescription>
            {t(
              "按专题分组讨论，成员可通过 @#channel 路由消息。",
              "Organize focused discussions. Members can target @#channel.",
            )}
          </DialogDescription>
        </DialogHeader>
        <div className="grid gap-3 py-1">
          <div className="grid gap-1.5">
            <label className="text-xs font-medium" htmlFor="swarm-channel-name">
              {t("频道名称", "Channel name")}
            </label>
            <Input
              id="swarm-channel-name"
              value={name}
              onChange={(e) => setName(e.target.value)}
              placeholder="e.g. backend, reviews, ui-qa"
              disabled={busy}
            />
            {sanitized && sanitized !== name.trim() && (
              <span className="text-[11px] text-muted-foreground">
                #{sanitized}
              </span>
            )}
          </div>
          <div className="grid gap-1.5">
            <label className="text-xs font-medium" htmlFor="swarm-channel-topic">
              {t("频道主题（可选）", "Topic (optional)")}
            </label>
            <Input
              id="swarm-channel-topic"
              value={topic}
              onChange={(e) => setTopic(e.target.value)}
              placeholder={t("说明该频道负责什么", "What this channel coordinates")}
              disabled={busy}
            />
          </div>
          {error && (
            <p className="text-xs text-destructive" role="alert">
              {error}
            </p>
          )}
        </div>
        <DialogFooter>
          <Button variant="outline" disabled={busy} onClick={() => onOpenChange(false)}>
            {t("取消", "Cancel")}
          </Button>
          <Button disabled={busy || !sanitized} onClick={() => void submit()}>
            {busy && <Spinner data-icon="inline-start" />}
            {t("创建频道", "Create")}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
