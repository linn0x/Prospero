import { describe, expect, it } from "vitest";
import {
  formatAccessibilitySnapshot,
  isLoopbackUrl,
  normalizeBrowserUrl,
  shouldRequireAgentApproval,
} from "../src/main/browser-cdp";
import { BrowserBridge } from "../src/main/browser-bridge";

describe("browser CDP helpers", () => {
  it("normalizes safe http(s) URLs and rejects unsafe schemes", () => {
    expect(normalizeBrowserUrl("localhost:3000")).toBe("http://localhost:3000/");
    expect(normalizeBrowserUrl("127.0.0.1:5173/app")).toBe("http://127.0.0.1:5173/app");
    expect(normalizeBrowserUrl("example.com/docs")).toBe("https://example.com/docs");
    expect(normalizeBrowserUrl("https://openai.com")).toBe("https://openai.com/");
    expect(() => normalizeBrowserUrl("file:///etc/passwd")).toThrow(/http/);
    expect(() => normalizeBrowserUrl("javascript:alert(1)")).toThrow(/http/);
    expect(() => normalizeBrowserUrl("data:text/html,<h1>hi</h1>")).toThrow(/http/);
  });

  it("detects loopback URLs accurately", () => {
    expect(isLoopbackUrl("http://localhost:3000/")).toBe(true);
    expect(isLoopbackUrl("http://127.0.0.1:8080")).toBe(true);
    expect(isLoopbackUrl("http://[::1]:5173")).toBe(true);
    expect(isLoopbackUrl("http://app.localhost:3000")).toBe(true);
    expect(isLoopbackUrl("https://github.com")).toBe(false);
  });

  it("enforces agent approval rules for external hosts and eval", () => {
    const trusted = new Set(["docs.example.com"]);

    expect(
      shouldRequireAgentApproval({
        action: "navigate",
        url: "http://localhost:3000/",
        devMode: false,
        trustedHosts: trusted,
      }),
    ).toBe(false);
    expect(
      shouldRequireAgentApproval({
        action: "press",
        url: "http://127.0.0.1:5173/app",
        devMode: false,
        trustedHosts: trusted,
      }),
    ).toBe(false);

    // eval on localhost requires Dev mode; external eval ALWAYS requires approval.
    expect(
      shouldRequireAgentApproval({
        action: "eval",
        url: "http://localhost:3000/",
        devMode: false,
        trustedHosts: trusted,
      }),
    ).toBe(true);
    expect(
      shouldRequireAgentApproval({
        action: "eval",
        url: "http://localhost:3000/",
        devMode: true,
        trustedHosts: trusted,
      }),
    ).toBe(false);
    expect(
      shouldRequireAgentApproval({
        action: "eval",
        url: "https://docs.example.com/guide",
        devMode: true,
        trustedHosts: trusted,
      }),
    ).toBe(true);

    // Non-eval actions on trusted hosts skip prompt; untrusted hosts require prompt.
    expect(
      shouldRequireAgentApproval({
        action: "click",
        url: "https://docs.example.com/guide",
        devMode: false,
        trustedHosts: trusted,
      }),
    ).toBe(false);
    expect(
      shouldRequireAgentApproval({
        action: "press",
        url: "https://untrusted.example.com/",
        devMode: true,
        trustedHosts: trusted,
      }),
    ).toBe(true);
  });

  it("formats accessibility trees with deterministic ref handles", () => {
    const result = formatAccessibilitySnapshot([
      {
        nodeId: "1",
        role: { value: "RootWebArea" },
        name: { value: "Demo App" },
        childIds: ["2", "3", "4"],
      },
      {
        nodeId: "2",
        role: { value: "heading" },
        name: { value: "Dashboard" },
        backendDOMNodeId: 101,
        childIds: [],
      },
      {
        nodeId: "3",
        role: { value: "textbox" },
        name: { value: "Search" },
        value: { value: "hello" },
        backendDOMNodeId: 102,
        childIds: [],
      },
      {
        nodeId: "4",
        role: { value: "button" },
        name: { value: "Submit" },
        backendDOMNodeId: 103,
        childIds: [],
      },
    ]);

    expect(result.nodeCount).toBe(3);
    expect(result.refs.get("e2")).toBe(102);
    expect(result.refs.get("e3")).toBe(103);
    expect(result.text).toContain('- textbox [ref=e2] "Search" value="hello"');
    expect(result.text).toContain('- button [ref=e3] "Submit"');

    const interactiveOnly = formatAccessibilitySnapshot(
      [
        { nodeId: "1", role: { value: "RootWebArea" }, childIds: ["2", "3"] },
        { nodeId: "2", role: { value: "heading" }, name: { value: "Title" }, backendDOMNodeId: 101 },
        { nodeId: "3", role: { value: "button" }, name: { value: "Go" }, backendDOMNodeId: 103 },
      ],
      { interactiveOnly: true },
    );
    expect(interactiveOnly.nodeCount).toBe(1);
    expect(interactiveOnly.text).toBe('- button [ref=e1] "Go"');
  });

  it("authenticates loopback BrowserBridge requests with Bearer token", async () => {
    const bridge = new BrowserBridge({
      getState: () => ({
        tabs: [],
        activeTabId: undefined,
        devMode: false,
        trustedHosts: [],
        devToolsOpen: false,
        consoleCount: 0,
        consoleErrorCount: 0,
        networkCount: 0,
        networkErrorCount: 0,
      }),
      executeAgentAction: async (req) => ({ ok: true, echoed: req.action }),
    });

    const { baseUrl, token } = await bridge.start();
    try {
      const unauth = await fetch(`${baseUrl}/v1/health`);
      expect(unauth.status).toBe(401);

      const health = await fetch(`${baseUrl}/v1/health`, {
        headers: { authorization: `Bearer ${token}` },
      });
      expect(health.status).toBe(200);
      expect(await health.json()).toMatchObject({ ok: true });

      const action = await fetch(`${baseUrl}/v1/action`, {
        method: "POST",
        headers: {
          authorization: `Bearer ${token}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({ action: "tabs", params: {} }),
      });
      expect(action.status).toBe(200);
      expect(await action.json()).toEqual({ ok: true, echoed: "tabs" });
    } finally {
      await bridge.stop();
    }
  });
});
