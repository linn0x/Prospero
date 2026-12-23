import type { SessionInfo } from "../../../shared/types";
import { projectForSession } from "../workspace-sidebar-state";
import { isProsperoBotSession } from "../workspace/session-presentation";

/** The session tabs on the rail, in display order. Keyboard navigation uses the same list, including while focus mode hides the rail. */
export function workspaceTabIds(
  projects: readonly string[],
  sessions: ReadonlyMap<string, SessionInfo>,
  openIds: readonly string[],
  botSessionId: string | undefined,
  activeWorkspace: string | undefined,
): string[] {
  const all = openIds.filter(id => {
    const session = sessions.get(id);
    return Boolean(session && id !== botSessionId && !isProsperoBotSession(session));
  });
  if (!activeWorkspace) return all;
  const scoped = all.filter(id => {
    const session = sessions.get(id)!;
    return (projectForSession(projects, session) ?? session.cwd) === activeWorkspace;
  });
  return scoped.length > 0 ? scoped : all;
}

/** Tab reached by a menu command: neighbours wrap around and tab-9 is always the last one. */
export function workspaceTabTarget(action: string, ids: readonly string[], activeId: string | undefined): string | undefined {
  if (ids.length === 0) return undefined;
  const index = activeId ? ids.indexOf(activeId) : -1;
  if (action === "next-tab") return ids[(index + 1) % ids.length];
  if (action === "previous-tab") return ids[index <= 0 ? ids.length - 1 : index - 1];
  const number = /^tab-([1-9])$/.exec(action)?.[1];
  return number === undefined ? undefined : number === "9" ? ids.at(-1) : ids[Number(number) - 1];
}
