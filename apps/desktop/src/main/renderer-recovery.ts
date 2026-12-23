import type { BrowserWindow } from "electron";

const WINDOW_MS = 60_000;
const MAX_RELOADS = 3;

/**
 * macOS can kill the page's process under memory pressure, which leaves an
 * empty window behind. Load the page again; sessions live in the daemon. If it
 * keeps dying, stop and try once more each time the user returns to the window.
 */
export function recoverRenderer(window: BrowserWindow, isQuitting: () => boolean): void {
  const contents = window.webContents;
  let reloads: number[] = [];
  const reload = (): void => {
    if (window.isDestroyed() || contents.isDestroyed() || isQuitting() || !contents.isCrashed()) return;
    contents.reload();
  };
  contents.on("render-process-gone", (_event, details) => {
    if (details.reason === "clean-exit" || isQuitting()) return;
    console.error(`Prospero renderer gone: ${details.reason} (${String(details.exitCode)})`);
    const now = Date.now();
    reloads = reloads.filter(time => now - time < WINDOW_MS);
    if (reloads.length >= MAX_RELOADS) return;
    reloads.push(now);
    setImmediate(reload);
  });
  window.on("focus", reload);
}
