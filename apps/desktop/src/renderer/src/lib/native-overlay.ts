export const OVERLAY_SELECTORS = [
  '[role="dialog"]',
  '[role="alertdialog"]',
  '[role="menu"]',
  '[role="listbox"]',
  '[data-slot="sheet-overlay"]',
  '[data-slot="dialog-overlay"]',
  '[data-slot="alert-dialog-overlay"]',
  '[data-slot="popover-content"]',
  '[data-slot="dropdown-menu-content"]',
  '[data-slot="context-menu-content"]',
  '[data-slot="select-content"]',
  '[data-slot="combobox-content"]',
  '[data-slot="menubar-content"]',
  '[data-slot="hover-card-content"]',
  '[data-slot="sheet-content"]',
  '[data-slot="dialog-content"]',
  '[data-slot="alert-dialog-content"]',
  '[data-base-ui-portal] [role="dialog"]',
  '[data-base-ui-portal] [role="alertdialog"]',
  '[data-base-ui-portal] [role="menu"]',
  '[data-base-ui-portal] [role="listbox"]',
  '[data-radix-popper-content-wrapper]',
].join(",");

const HIDDEN_OVERLAY_SELECTOR = '[aria-hidden="true"], [hidden], [inert]';
const CLOSING_OVERLAY_SELECTOR = '[data-closed], [data-ending-style], [data-state="closed"]';

function parseMaxCssDurationMs(value: string | undefined): number {
  if (!value) return 0;
  let max = 0;
  for (const part of value.split(",")) {
    const token = part.trim().toLowerCase();
    if (!token) continue;
    if (token.endsWith("ms")) {
      const n = Number.parseFloat(token.slice(0, -2));
      if (Number.isFinite(n) && n > max) max = n;
    } else if (token.endsWith("s")) {
      const n = Number.parseFloat(token.slice(0, -1)) * 1000;
      if (Number.isFinite(n) && n > max) max = n;
    }
  }
  return max;
}

function hasActiveExitMotion(style: CSSStyleDeclaration): boolean {
  const transitionMs = parseMaxCssDurationMs(style.transitionDuration);
  const animationMs =
    style.animationName && style.animationName !== "none"
      ? parseMaxCssDurationMs(style.animationDuration)
      : 0;
  return transitionMs > 1 || animationMs > 1;
}

function nodeIntersectsOverlay(node: Node): boolean {
  if (!(node instanceof Element)) return false;
  return node.matches(OVERLAY_SELECTORS) || Boolean(node.closest(OVERLAY_SELECTORS) || node.querySelector(OVERLAY_SELECTORS));
}

export function inspectOverlayCoverage(rect: DOMRect, hostElement?: HTMLElement | null): { covered: boolean; closing: boolean } {
  if (rect.width <= 0 || rect.height <= 0) return { covered: false, closing: false };
  for (const element of document.querySelectorAll<HTMLElement>(OVERLAY_SELECTORS)) {
    if (!element.isConnected) continue;
    if (hostElement && (element === hostElement || hostElement.contains(element))) continue;
    if (element.matches(HIDDEN_OVERLAY_SELECTOR) || element.closest(HIDDEN_OVERLAY_SELECTOR)) continue;
    const isClosing = element.matches(CLOSING_OVERLAY_SELECTOR) || Boolean(element.closest(CLOSING_OVERLAY_SELECTOR));
    const box = element.getBoundingClientRect();
    if (box.width <= 0 || box.height <= 0 || box.left >= rect.right || box.right <= rect.left || box.top >= rect.bottom || box.bottom <= rect.top) continue;
    const style = getComputedStyle(element);
    if (style.display === "none" || style.visibility === "hidden") continue;
    const opacity = Number.parseFloat(style.opacity);
    if (style.opacity === "0" || (Number.isFinite(opacity) && opacity <= 0.02)) continue;
    if (isClosing) {
      if (!hasActiveExitMotion(style)) continue;
      return { covered: true, closing: true };
    }
    if (style.pointerEvents === "none") continue;
    return { covered: true, closing: false };
  }
  return { covered: false, closing: false };
}

export function overlayCovers(rect: DOMRect, hostElement?: HTMLElement | null): boolean {
  return inspectOverlayCoverage(rect, hostElement).covered;
}

export type NativeOverlayLayoutSubscriber = {
  getElement: () => HTMLElement | null;
  onFlush: () => void;
};

const layoutSubscribers = new Set<NativeOverlayLayoutSubscriber>();
let sharedMutationObserver: MutationObserver | undefined;
let sharedFlushFrame: number | undefined;
let sharedDirtyAll = false;
const sharedDirtyTargets = new Set<Node>();

function runSharedFlush(): void {
  sharedFlushFrame = undefined;
  const dirtyAll = sharedDirtyAll;
  sharedDirtyAll = false;
  const targets = dirtyAll ? [] : [...sharedDirtyTargets];
  sharedDirtyTargets.clear();
  for (const subscriber of layoutSubscribers) {
    const element = subscriber.getElement();
    if (!element?.isConnected) continue;
    if (dirtyAll || targets.some(target => target.contains(element))) {
      subscriber.onFlush();
    }
  }
}

function requestSharedFlush(dirtyAll: boolean): void {
  if (dirtyAll) {
    sharedDirtyAll = true;
    sharedDirtyTargets.clear();
  }
  if (sharedFlushFrame !== undefined) return;
  sharedFlushFrame = requestAnimationFrame(runSharedFlush);
}

function handleGlobalLayoutEvent(): void {
  requestSharedFlush(true);
}

function handleScrollEvent(event: Event): void {
  const target = event.target;
  if (
    !target ||
    target === document ||
    target === document.documentElement ||
    target === document.body
  ) {
    requestSharedFlush(true);
    return;
  }
  if (target instanceof Node) {
    if (nodeIntersectsOverlay(target)) {
      requestSharedFlush(true);
      return;
    }
    for (const subscriber of layoutSubscribers) {
      const element = subscriber.getElement();
      if (element && target.contains(element)) {
        sharedDirtyTargets.add(target);
        requestSharedFlush(false);
        return;
      }
    }
  }
}

export function subscribeOverlayLayoutChanges(subscriber: NativeOverlayLayoutSubscriber): () => void {
  if (layoutSubscribers.size === 0 && typeof document !== "undefined") {
    sharedMutationObserver = new MutationObserver(records => {
      if (sharedDirtyAll) return;
      let affectsAny = false;
      for (const record of records) {
        const target = record.target;
        if (
          target === document.body ||
          target === document.documentElement ||
          (target instanceof Element && target.parentElement === document.body) ||
          nodeIntersectsOverlay(target)
        ) {
          requestSharedFlush(true);
          return;
        }
        for (const added of record.addedNodes) {
          if (nodeIntersectsOverlay(added)) {
            requestSharedFlush(true);
            return;
          }
        }
        for (const removed of record.removedNodes) {
          if (nodeIntersectsOverlay(removed)) {
            requestSharedFlush(true);
            return;
          }
        }
        sharedDirtyTargets.add(target);
        affectsAny = true;
      }
      if (affectsAny) requestSharedFlush(false);
    });
    sharedMutationObserver.observe(document.documentElement, {
      subtree: true,
      childList: true,
      attributes: true,
      attributeFilter: [
        "class",
        "style",
        "open",
        "data-state",
        "data-open",
        "data-closed",
        "data-starting-style",
        "data-ending-style",
        "aria-hidden",
        "hidden",
        "inert",
      ],
    });
    window.addEventListener("resize", handleGlobalLayoutEvent);
    window.addEventListener("scroll", handleScrollEvent, true);
    document.addEventListener("visibilitychange", handleGlobalLayoutEvent);
    document.documentElement.addEventListener("transitionend", handleGlobalLayoutEvent, true);
    document.documentElement.addEventListener("animationend", handleGlobalLayoutEvent, true);
  }
  layoutSubscribers.add(subscriber);
  return () => {
    layoutSubscribers.delete(subscriber);
    if (layoutSubscribers.size === 0) {
      sharedMutationObserver?.disconnect();
      sharedMutationObserver = undefined;
      if (sharedFlushFrame !== undefined) {
        cancelAnimationFrame(sharedFlushFrame);
        sharedFlushFrame = undefined;
      }
      sharedDirtyAll = false;
      sharedDirtyTargets.clear();
      if (typeof document !== "undefined") {
        window.removeEventListener("resize", handleGlobalLayoutEvent);
        window.removeEventListener("scroll", handleScrollEvent, true);
        document.removeEventListener("visibilitychange", handleGlobalLayoutEvent);
        document.documentElement.removeEventListener("transitionend", handleGlobalLayoutEvent, true);
        document.documentElement.removeEventListener("animationend", handleGlobalLayoutEvent, true);
      }
    }
  };
}
