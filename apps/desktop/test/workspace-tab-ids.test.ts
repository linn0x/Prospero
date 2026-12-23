import { describe, expect, it } from "vitest";
import { workspaceTabIds, workspaceTabTarget } from "../src/renderer/src/app-shell/workspace-tab-ids";
import type { SessionInfo } from "../src/shared/types";

const session = (id: string, cwd: string): [string, SessionInfo] => [id, { id, cwd, agent: "codex", kind: "pty", status: "running" } as unknown as SessionInfo];
const sessions = new Map([session("a", "/one"), session("b", "/two"), session("c", "/one/nested"), session("bot", "/one")]);

describe("workspace tab navigation", () => {
  it("scopes tabs to the active workspace in the user's order", () => {
    const open = ["c", "missing", "b", "bot", "a"];
    expect(workspaceTabIds(["/one", "/two"], sessions, open, "bot", "/one")).toEqual(["c", "a"]);
    expect(workspaceTabIds(["/one", "/two"], sessions, open, "bot", undefined)).toEqual(["c", "b", "a"]);
    // No open tab belongs to the workspace: the rail falls back to every tab.
    expect(workspaceTabIds(["/one", "/two"], sessions, ["b"], "bot", "/one")).toEqual(["b"]);
  });

  it("wraps around, and treats tab-9 as the last tab", () => {
    const ids = ["a", "b", "c"];
    expect(workspaceTabTarget("next-tab", ids, "c")).toBe("a");
    expect(workspaceTabTarget("previous-tab", ids, "a")).toBe("c");
    expect(workspaceTabTarget("next-tab", ids, undefined)).toBe("a");
    expect(workspaceTabTarget("previous-tab", ids, undefined)).toBe("c");
    expect(workspaceTabTarget("tab-2", ids, "a")).toBe("b");
    expect(workspaceTabTarget("tab-5", ids, "a")).toBeUndefined();
    expect(workspaceTabTarget("tab-9", ids, "a")).toBe("c");
    expect(workspaceTabTarget("next-tab", [], "a")).toBeUndefined();
  });
});
