import { useEffect, useMemo, useState } from "react";
import { ExternalLink, GitBranch, X } from "lucide-react";
import type {
  DesktopSnapshot,
  SessionInfo,
  SwarmMember,
} from "../../../shared/types";
import { AgentLogo } from "../AgentLogo";
import { ChatPane } from "../ChatPane";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { useLocale } from "../locale";

function pathBasename(value: string): string {
  return value.split(/[\\/]/).filter(Boolean).at(-1) || value;
}

/** Right collapsible inspector mounting Prospero's existing ChatPane for a Swarm member session. */
export function SwarmMemberInspector({
  member,
  snapshot,
  onClose,
  onOpenFullSession,
}: {
  member: SwarmMember | undefined;
  snapshot: DesktopSnapshot;
  onClose: () => void;
  onOpenFullSession?: ((sessionId: string, session?: SessionInfo) => void) | undefined;
}) {
  const { t } = useLocale();
  const [hydratedSession, setHydratedSession] = useState<SessionInfo | undefined>(
    undefined,
  );

  const liveSession = useMemo(() => {
    if (!member) return undefined;
    return snapshot.daemon.sessions.find((item) => item.id === member.sessionId);
  }, [member, snapshot.daemon.sessions]);

  useEffect(() => {
    if (!member || liveSession) {
      setHydratedSession(undefined);
      return;
    }
    if (typeof window.prospero?.listSessions !== "function") return;
    let cancelled = false;
    void window.prospero
      .listSessions({ ids: [member.sessionId], limit: 1 })
      .then((page) => {
        if (cancelled) return;
        const found = page.items.find((item) => item.id === member.sessionId);
        if (found) setHydratedSession(found);
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, [liveSession, member]);

  const resolvedSession = useMemo<SessionInfo | undefined>(() => {
    if (!member) return undefined;
    if (liveSession) return liveSession;
    if (hydratedSession) return hydratedSession;
    return {
      id: member.sessionId,
      agent: member.agent,
      kind: "structured",
      historyMode: "paged" as const,
      title: `@${member.name}`,
      cwd: member.workspacePath,
      status:
        member.state === "working"
          ? "running"
          : member.state === "killed"
            ? "died"
            : "idle",
      ...(member.accountId ? { accountId: member.accountId } : {}),
      ...(member.model ? { model: member.model } : {}),
      ...(member.effort ? { effort: member.effort } : {}),
    };
  }, [hydratedSession, liveSession, member]);

  const resolvedAccount = useMemo(() => {
    const id = resolvedSession?.accountId ?? member?.accountId;
    if (!id) return undefined;
    return snapshot.accounts.find((item) => item["id"] === id);
  }, [member?.accountId, resolvedSession?.accountId, snapshot.accounts]);

  if (!member || !resolvedSession) {
    return null;
  }

  return (
    <aside
      className="swarm-inspector-pane"
      aria-label={t(`检查成员 @${member.name}`, `Inspect @${member.name}`)}
      data-testid="swarm-member-inspector"
    >
      <header className="swarm-inspector-bar">
        <div className="swarm-inspector-identity">
          <span className="swarm-member-dot" data-state={member.state} />
          <AgentLogo agent={member.agent} size={14} decorative />
          <div className="min-w-0">
            <div className="flex items-center gap-1.5">
              <strong className="truncate text-xs font-semibold">@{member.name}</strong>
              <Badge variant="outline" className="h-4 px-1.5 text-[10px]">
                {member.state}
              </Badge>
            </div>
            <div className="flex items-center gap-1.5 text-[10.5px] text-muted-foreground">
              {member.model && <span className="truncate font-mono">{member.model}</span>}
              <span
                className="inline-flex items-center gap-1 truncate"
                title={member.workspacePath}
              >
                {member.workspaceMode !== "inherit" && <GitBranch className="size-2.5" />}
                {pathBasename(member.workspacePath)}
              </span>
            </div>
          </div>
        </div>

        <div className="flex items-center gap-1 shrink-0">
          {onOpenFullSession && (
            <Button
              variant="ghost"
              size="icon-sm"
              title={t("在工作区中打开完整会话", "Open full session in workspace")}
              aria-label={t("在工作区中打开完整会话", "Open full session in workspace")}
              onClick={() => onOpenFullSession(resolvedSession.id, resolvedSession)}
            >
              <ExternalLink className="size-3.5" />
            </Button>
          )}
          <Button
            variant="ghost"
            size="icon-sm"
            title={t("关闭检查器", "Close inspector")}
            aria-label={t("关闭检查器", "Close inspector")}
            onClick={onClose}
          >
            <X className="size-3.5" />
          </Button>
        </div>
      </header>

      <div className="swarm-inspector-body">
        <ChatPane
          key={resolvedSession.id}
          session={resolvedSession}
          account={resolvedAccount}
          snapshot={snapshot}
        />
      </div>
    </aside>
  );
}
