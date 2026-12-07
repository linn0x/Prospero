import { afterEach, describe, expect, it, vi } from "vitest";

const { FakeWebContentsView, createdViews, mockState } = vi.hoisted(() => {
  type LoadBehavior = (url: string) => Promise<void>;

  const views: InstanceType<typeof FakeWebContentsViewClass>[] = [];
  const state = {
    nextLoadBehavior: null as LoadBehavior | null,
  };

  class SimpleEmitter {
    on(_event: string, _listener: (...args: unknown[]) => void): this {
      return this;
    }
    once(_event: string, _listener: (...args: unknown[]) => void): this {
      return this;
    }
    off(_event: string, _listener: (...args: unknown[]) => void): this {
      return this;
    }
  }

  class FakeDebugger extends SimpleEmitter {
    private attached = false;

    isAttached(): boolean {
      return this.attached;
    }

    attach(_version?: string): void {
      this.attached = true;
    }

    detach(): void {
      this.attached = false;
    }

    async sendCommand(_method: string, _params?: unknown): Promise<unknown> {
      return {};
    }
  }

  class FakeWebContents extends SimpleEmitter {
    debugger = new FakeDebugger();
    navigationHistory = {
      canGoBack: () => false,
      canGoForward: () => false,
      goBack: () => undefined,
      goForward: () => undefined,
    };
    destroyed = false;

    constructor(private owner: FakeWebContentsViewClass) {
      super();
    }

    setWindowOpenHandler(_handler: unknown): void {}

    isDestroyed(): boolean {
      return this.destroyed;
    }

    isDevToolsOpened(): boolean {
      return false;
    }

    async loadURL(url: string): Promise<void> {
      if (state.nextLoadBehavior) {
        const behavior = state.nextLoadBehavior;
        state.nextLoadBehavior = null;
        return behavior(url);
      }
    }

    reload(): void {}

    stop(): void {}

    close(_opts?: unknown): void {
      this.destroyed = true;
      // Electron 43 clears webContents on the view right after closing.
      (this.owner as unknown as { webContents: FakeWebContents | undefined }).webContents = undefined;
    }
  }

  class FakeWebContentsViewClass {
    visible = false;
    bounds = { x: 0, y: 0, width: 0, height: 0 };
    webContents: FakeWebContents;

    constructor(_opts?: unknown) {
      this.webContents = new FakeWebContents(this);
      views.push(this);
    }

    setVisible(visible: boolean): void {
      this.visible = visible;
    }

    setBounds(bounds: { x: number; y: number; width: number; height: number }): void {
      this.bounds = bounds;
    }
  }

  return {
    FakeWebContentsView: FakeWebContentsViewClass,
    createdViews: views,
    mockState: state,
  };
});

vi.mock("electron", () => ({
  WebContentsView: FakeWebContentsView,
  session: {
    fromPartition: () => ({
      setPermissionRequestHandler: () => undefined,
    }),
  },
}));

import { BrowserManager } from "../src/main/browser-manager";

function createFakeWindow() {
  const children = new Set<unknown>();
  return {
    children,
    isDestroyed: () => false,
    webContents: {
      isDestroyed: () => false,
      getZoomFactor: () => 1,
    },
    contentView: {
      addChildView: (view: unknown) => {
        children.add(view);
      },
      removeChildView: (view: unknown) => {
        children.delete(view);
      },
    },
  };
}

describe("BrowserManager", () => {
  const managers: BrowserManager[] = [];

  afterEach(() => {
    while (managers.length > 0) {
      managers.pop()!.destroy();
    }
    createdViews.length = 0;
    mockState.nextLoadBehavior = null;
  });

  function createManager() {
    const win = createFakeWindow();
    const manager = new BrowserManager(
      () => win as unknown as Electron.BrowserWindow,
      () => undefined,
    );
    managers.push(manager);
    return { manager, win };
  }

  it("ignores stale hidden bounds from another ownerId", async () => {
    const { manager } = createManager();
    await manager.newTab();
    const view = createdViews[0]!;

    manager.setBounds({ x: 10, y: 20, width: 400, height: 300, visible: true, ownerId: "pane-a" });
    expect(view.visible).toBe(true);

    manager.setBounds({ x: 15, y: 25, width: 420, height: 320, visible: true, ownerId: "pane-b" });
    expect(view.visible).toBe(true);

    // Out-of-order hide from previous owner must not hide active owner-b view.
    manager.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false, ownerId: "pane-a" });
    expect(view.visible).toBe(true);

    // Active owner-b hide does hide the view.
    manager.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false, ownerId: "pane-b" });
    expect(view.visible).toBe(false);
  });

  it("does not throw if a tab is closed while loadURL is still in flight", async () => {
    const { manager } = createManager();

    let resolveNewTabLoad!: () => void;
    mockState.nextLoadBehavior = () =>
      new Promise<void>((resolve) => {
        resolveNewTabLoad = resolve;
      });
    const newTabPromise = manager.newTab("http://localhost:3000/");
    const firstId = manager.getState().activeTabId!;
    await manager.closeTab(firstId);
    resolveNewTabLoad();
    await expect(newTabPromise).resolves.toMatchObject({ tabs: [] });

    await manager.newTab();
    const secondId = manager.getState().activeTabId!;
    let rejectNavigateLoad!: (err: Error) => void;
    mockState.nextLoadBehavior = () =>
      new Promise<void>((_resolve, reject) => {
        rejectNavigateLoad = reject;
      });
    const navPromise = manager.navigate("http://localhost:3000/", secondId);
    await manager.closeTab(secondId);
    rejectNavigateLoad(Object.assign(new Error("ERR_CONNECTION_REFUSED"), { code: "ERR_CONNECTION_REFUSED", errno: -102 }));
    await expect(navPromise).resolves.toMatchObject({ tabs: [] });
  });

  it("returns ok:false with loadError for agent open on network failure while UI navigate stays tolerant", async () => {
    const { manager } = createManager();

    mockState.nextLoadBehavior = async () => {
      throw Object.assign(new Error("net::ERR_CONNECTION_REFUSED"), {
        code: "ERR_CONNECTION_REFUSED",
        errno: -102,
      });
    };
    const uiSnapshot = await manager.navigate("http://localhost:39999/");
    expect(uiSnapshot.tabs[0]?.lastError).toContain("ERR_CONNECTION_REFUSED");

    mockState.nextLoadBehavior = async () => {
      throw Object.assign(new Error("net::ERR_CONNECTION_REFUSED"), {
        code: "ERR_CONNECTION_REFUSED",
        errno: -102,
      });
    };
    const agentResult = await manager.executeAgentAction({
      action: "open",
      params: { url: "http://localhost:39999/" },
    });
    expect(agentResult.ok).toBe(false);
    expect(agentResult["loadError"]).toContain("ERR_CONNECTION_REFUSED");
    expect(agentResult["error"]).toContain("ERR_CONNECTION_REFUSED");
  });

  it("does not block read-only actions behind handoff and rejects handoff cleanly on destroy", async () => {
    const { manager } = createManager();
    await manager.newTab("http://localhost:3000/");

    const handoffPromise = manager.executeAgentAction({
      action: "handoff",
      params: { reason: "Please sign in" },
    });

    // Wait a tick so handoff enters humanTakeover state.
    await Promise.resolve();
    expect(manager.getState().humanTakeover?.reason).toBe("Please sign in");

    // Read-only actions must resolve immediately instead of waiting on handoff.
    const tabsResult = await manager.executeAgentAction({ action: "tabs" });
    expect(tabsResult.ok).toBe(true);
    const consoleResult = await manager.executeAgentAction({ action: "console" });
    expect(consoleResult.ok).toBe(true);
    const networkResult = await manager.executeAgentAction({ action: "network" });
    expect(networkResult.ok).toBe(true);

    // destroy() must settle pending handoff cleanly instead of leaving the promise dangling.
    manager.destroy();
    await expect(handoffPromise).rejects.toThrow(/已关闭/);
  });

  it("does not throw when setBounds runs after window webContents is destroyed", async () => {
    let destroyed = false;
    const win = createFakeWindow();
    win.webContents.isDestroyed = () => destroyed;
    win.webContents.getZoomFactor = () => {
      if (destroyed) throw new TypeError("Object has been destroyed");
      return 1;
    };
    const manager = new BrowserManager(
      () => win as unknown as Electron.BrowserWindow,
      () => undefined,
    );
    managers.push(manager);

    await manager.newTab();
    manager.setBounds({ x: 10, y: 20, width: 400, height: 300, visible: true });

    destroyed = true;
    expect(() => manager.setBounds({ x: 0, y: 0, width: 0, height: 0, visible: false })).not.toThrow();
  });
});
