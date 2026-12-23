import { EventEmitter } from "node:events";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import type { BrowserWindow } from "electron";
import { recoverRenderer } from "../src/main/renderer-recovery";

function setup() {
  const state = { crashed: false, quitting: false };
  const contents = Object.assign(new EventEmitter(), {
    isDestroyed: () => false,
    isCrashed: () => state.crashed,
    reload: vi.fn(() => { state.crashed = false; }),
  });
  const window = Object.assign(new EventEmitter(), { webContents: contents, isDestroyed: () => false });
  recoverRenderer(window as unknown as BrowserWindow, () => state.quitting);
  const die = (reason = "killed"): void => {
    state.crashed = true;
    contents.emit("render-process-gone", {}, { reason, exitCode: 9 });
    vi.advanceTimersByTime(1);
  };
  return { state, contents, window, die };
}

beforeEach(() => { vi.useFakeTimers(); vi.spyOn(console, "error").mockImplementation(() => undefined); });
afterEach(() => { vi.useRealTimers(); vi.restoreAllMocks(); });

it("reloads the page after its process is killed", () => {
  const { contents, die } = setup();
  die();
  expect(contents.reload).toHaveBeenCalledTimes(1);
});

it("stops a crash loop, then retries when the user returns", () => {
  const { contents, window, die } = setup();
  for (let i = 0; i < 5; i++) die("crashed");
  expect(contents.reload).toHaveBeenCalledTimes(3);
  window.emit("focus");
  expect(contents.reload).toHaveBeenCalledTimes(4);
  window.emit("focus");
  expect(contents.reload).toHaveBeenCalledTimes(4);
});

it("leaves the page alone on quit or a clean exit", () => {
  const { state, contents, die } = setup();
  die("clean-exit");
  state.quitting = true;
  die();
  expect(contents.reload).not.toHaveBeenCalled();
});
