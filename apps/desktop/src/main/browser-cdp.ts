import type { Debugger } from "electron";

export type CdpAXValue = {
  type?: string;
  value?: unknown;
};

export type CdpAXProperty = {
  name: string;
  value?: CdpAXValue;
};

export type CdpAXNode = {
  nodeId: string;
  ignored?: boolean;
  role?: CdpAXValue;
  name?: CdpAXValue;
  value?: CdpAXValue;
  description?: CdpAXValue;
  properties?: CdpAXProperty[];
  childIds?: string[];
  backendDOMNodeId?: number;
};

export type SnapshotResult = {
  text: string;
  refs: Map<string, number>;
  nodeCount: number;
};

const INTERACTIVE_ROLES = new Set([
  "button",
  "link",
  "textbox",
  "searchbox",
  "combobox",
  "listbox",
  "option",
  "checkbox",
  "radio",
  "switch",
  "tab",
  "menuitem",
  "menuitemcheckbox",
  "menuitemradio",
  "slider",
  "spinbutton",
  "treeitem",
]);

const SKIP_ROLES = new Set(["none", "generic", "InlineTextBox", "LineBreak"]);

export function normalizeBrowserUrl(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > 8192 || /[\u0000-\u001f\u007f]/.test(trimmed)) {
    throw new Error("URL 无效 / Invalid URL");
  }

  let candidate: string;
  if (/^https?:\/\//i.test(trimmed)) {
    candidate = trimmed;
  } else if (/^(?:localhost|127\.0\.0\.1|\[::1\])(?::\d{1,5})?(?:[/?#].*)?$/i.test(trimmed)) {
    candidate = `http://${trimmed}`;
  } else if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed)) {
    if (/^[a-zA-Z0-9.-]+:\d{1,5}(?:[/?#].*)?$/.test(trimmed)) {
      candidate = `https://${trimmed}`;
    } else {
      throw new Error("仅支持 http:// 与 https:// 地址 / Only http:// and https:// URLs are allowed");
    }
  } else {
    candidate = `https://${trimmed}`;
  }

  let parsed: URL;
  try {
    parsed = new URL(candidate);
  } catch {
    throw new Error(`URL 格式无效: ${trimmed}`);
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    throw new Error("仅支持 http:// 与 https:// 地址 / Only http:// and https:// URLs are allowed");
  }
  if (!parsed.hostname) {
    throw new Error("URL 缺少主机名 / URL is missing a hostname");
  }
  return parsed.toString();
}

export function isLoopbackUrl(rawUrl: string): boolean {
  try {
    const parsed = new URL(rawUrl);
    const host = parsed.hostname.toLowerCase();
    return (
      host === "localhost" ||
      host === "127.0.0.1" ||
      host === "::1" ||
      host === "[::1]" ||
      host.endsWith(".localhost")
    );
  } catch {
    return false;
  }
}

export function urlHost(rawUrl: string): string {
  try {
    return new URL(rawUrl).host.toLowerCase();
  } catch {
    return "";
  }
}

export function shouldRequireAgentApproval(options: {
  action: string;
  url: string;
  devMode: boolean;
  trustedHosts: ReadonlySet<string>;
}): boolean {
  const isLocal = isLoopbackUrl(options.url);
  if (options.action === "eval") {
    return !(options.devMode && isLocal);
  }
  if (isLocal) return false;
  const host = urlHost(options.url);
  if (host && options.trustedHosts.has(host)) return false;
  return true;
}

function axString(value: CdpAXValue | undefined): string {
  if (!value || value.value === undefined || value.value === null) return "";
  return String(value.value).replace(/\s+/g, " ").trim();
}

function axProp(node: CdpAXNode, name: string): unknown {
  return node.properties?.find((prop) => prop.name === name)?.value?.value;
}

export function formatAccessibilitySnapshot(
  nodes: CdpAXNode[],
  options: { interactiveOnly?: boolean | undefined; maxNodes?: number | undefined } = {},
): SnapshotResult {
  const interactiveOnly = options.interactiveOnly === true;
  const maxNodes = options.maxNodes ?? 400;
  const byId = new Map<string, CdpAXNode>();
  const childIds = new Set<string>();
  for (const node of nodes) {
    byId.set(node.nodeId, node);
    for (const childId of node.childIds ?? []) {
      childIds.add(childId);
    }
  }

  const roots = nodes.filter((node) => !childIds.has(node.nodeId));
  if (roots.length === 0 && nodes.length > 0) roots.push(nodes[0]!);

  const refs = new Map<string, number>();
  const lines: string[] = [];
  let refSeq = 1;
  let emitted = 0;

  const visit = (node: CdpAXNode, depth: number, parentName: string): void => {
    if (emitted >= maxNodes) return;
    const role = axString(node.role);
    const name = axString(node.name);
    const value = axString(node.value);
    const focusable = axProp(node, "focusable") === true;
    const isInteractive = INTERACTIVE_ROLES.has(role) || (focusable && role !== "RootWebArea" && role !== "WebArea");

    const skipStaticDuplicate = role === "StaticText" && (!name || name === parentName);
    const shouldRender =
      !node.ignored &&
      !SKIP_ROLES.has(role) &&
      !skipStaticDuplicate &&
      (interactiveOnly
        ? isInteractive
        : role === "RootWebArea" ||
          role === "WebArea" ||
          isInteractive ||
          Boolean(name) ||
          Boolean(value));

    let nextDepth = depth;
    if (shouldRender && role !== "RootWebArea" && role !== "WebArea") {
      const parts: string[] = [role || "element"];
      if (node.backendDOMNodeId && (isInteractive || Boolean(name) || Boolean(value))) {
        const ref = `e${refSeq++}`;
        refs.set(ref, node.backendDOMNodeId);
        parts.push(`[ref=${ref}]`);
      }
      if (name) {
        parts.push(JSON.stringify(name.slice(0, 140)));
      }
      if (value && value !== name) {
        parts.push(`value=${JSON.stringify(value.slice(0, 120))}`);
      }
      const attrs: string[] = [];
      const checked = axProp(node, "checked");
      if (checked !== undefined && checked !== "false" && checked !== false) {
        attrs.push(`checked=${String(checked)}`);
      }
      if (axProp(node, "disabled") === true) attrs.push("disabled");
      if (axProp(node, "expanded") === true) attrs.push("expanded");
      if (axProp(node, "selected") === true) attrs.push("selected");
      if (attrs.length > 0) parts.push(`(${attrs.join(", ")})`);

      lines.push(`${"  ".repeat(Math.min(depth, 8))}- ${parts.join(" ")}`);
      emitted += 1;
      nextDepth = depth + 1;
    }

    const nextParentName = name || parentName;
    for (const childId of node.childIds ?? []) {
      const child = byId.get(childId);
      if (child) visit(child, nextDepth, nextParentName);
      if (emitted >= maxNodes) break;
    }
  };

  for (const root of roots) {
    visit(root, 0, "");
    if (emitted >= maxNodes) break;
  }

  return {
    text: lines.join("\n"),
    refs,
    nodeCount: emitted,
  };
}

export async function attachCdp(dbg: Debugger): Promise<void> {
  if (!dbg.isAttached()) {
    dbg.attach("1.3");
  }
  await Promise.allSettled([
    dbg.sendCommand("Runtime.enable"),
    dbg.sendCommand("Network.enable"),
    dbg.sendCommand("Page.enable"),
    dbg.sendCommand("DOM.enable"),
    dbg.sendCommand("Accessibility.enable"),
  ]);
}

export async function captureSnapshot(
  dbg: Debugger,
  options: { interactiveOnly?: boolean | undefined; maxNodes?: number | undefined } = {},
): Promise<SnapshotResult> {
  await attachCdp(dbg);
  const { nodes } = (await dbg.sendCommand("Accessibility.getFullAXTree")) as {
    nodes?: CdpAXNode[];
  };
  return formatAccessibilitySnapshot(nodes ?? [], options);
}

type TargetLocator = { ref?: string | undefined; selector?: string | undefined };

async function resolveBackendNodeId(
  dbg: Debugger,
  refs: Map<string, number>,
  target: TargetLocator,
): Promise<{ backendNodeId?: number; nodeId?: number }> {
  if (target.ref) {
    const backendNodeId = refs.get(target.ref);
    if (!backendNodeId) {
      throw new Error(`未找到元素引用 ${target.ref}，请先重新执行 browser snapshot`);
    }
    return { backendNodeId };
  }
  if (target.selector) {
    const doc = (await dbg.sendCommand("DOM.getDocument", { depth: 0 })) as {
      root?: { nodeId: number };
    };
    const rootId = doc.root?.nodeId;
    if (!rootId) throw new Error("无法获取页面 DOM 根节点");
    const queried = (await dbg.sendCommand("DOM.querySelector", {
      nodeId: rootId,
      selector: target.selector,
    })) as { nodeId?: number };
    if (!queried.nodeId) {
      throw new Error(`未匹配到选择器元素: ${target.selector}`);
    }
    return { nodeId: queried.nodeId };
  }
  throw new Error("必须提供 ref 或 selector");
}

async function resolveTargetCenter(
  dbg: Debugger,
  refs: Map<string, number>,
  target: TargetLocator,
): Promise<{ x: number; y: number; backendNodeId?: number; nodeId?: number }> {
  await attachCdp(dbg);
  const resolved = await resolveBackendNodeId(dbg, refs, target);
  const params = resolved.backendNodeId
    ? { backendNodeId: resolved.backendNodeId }
    : { nodeId: resolved.nodeId };

  await dbg.sendCommand("DOM.scrollIntoViewIfNeeded", params).catch(() => undefined);

  try {
    const { model } = (await dbg.sendCommand("DOM.getBoxModel", params)) as {
      model?: { content?: number[]; border?: number[] };
    };
    const quad = model?.border ?? model?.content;
    if (quad && quad.length >= 8) {
      const xs = [quad[0]!, quad[2]!, quad[4]!, quad[6]!];
      const ys = [quad[1]!, quad[3]!, quad[5]!, quad[7]!];
      const x = (Math.min(...xs) + Math.max(...xs)) / 2;
      const y = (Math.min(...ys) + Math.max(...ys)) / 2;
      if (Number.isFinite(x) && Number.isFinite(y)) {
        return { x, y, ...resolved };
      }
    }
  } catch {
    /* Fall back to getBoundingClientRect via Runtime.callFunctionOn. */
  }

  const remote = (await dbg.sendCommand("DOM.resolveNode", params)) as {
    object?: { objectId?: string };
  };
  const objectId = remote.object?.objectId;
  if (!objectId) throw new Error("无法解析目标元素坐标");

  const rectResult = (await dbg.sendCommand("Runtime.callFunctionOn", {
    objectId,
    functionDeclaration: `function() {
      const r = this.getBoundingClientRect();
      return { x: r.left + r.width / 2, y: r.top + r.height / 2, width: r.width, height: r.height };
    }`,
    returnByValue: true,
  })) as { result?: { value?: { x: number; y: number; width: number; height: number } } };

  const rect = rectResult.result?.value;
  if (!rect || (rect.width === 0 && rect.height === 0)) {
    throw new Error("目标元素当前不可见或尺寸为 0");
  }
  return { x: rect.x, y: rect.y, ...resolved };
}

export async function clickTarget(
  dbg: Debugger,
  refs: Map<string, number>,
  target: TargetLocator,
  options: { button?: "left" | "right" | "middle"; clickCount?: number } = {},
): Promise<{ x: number; y: number }> {
  const { x, y } = await resolveTargetCenter(dbg, refs, target);
  const button = options.button ?? "left";
  const clickCount = options.clickCount ?? 1;
  await dbg.sendCommand("Input.dispatchMouseEvent", {
    type: "mouseMoved",
    x,
    y,
    button: "none",
  });
  await dbg.sendCommand("Input.dispatchMouseEvent", {
    type: "mousePressed",
    x,
    y,
    button,
    clickCount,
  });
  await dbg.sendCommand("Input.dispatchMouseEvent", {
    type: "mouseReleased",
    x,
    y,
    button,
    clickCount,
  });
  return { x: Math.round(x), y: Math.round(y) };
}

const KEY_DEFS: Record<string, { key: string; code: string; keyCode: number; text?: string }> = {
  enter: { key: "Enter", code: "Enter", keyCode: 13, text: "\r" },
  return: { key: "Enter", code: "Enter", keyCode: 13, text: "\r" },
  tab: { key: "Tab", code: "Tab", keyCode: 9 },
  escape: { key: "Escape", code: "Escape", keyCode: 27 },
  esc: { key: "Escape", code: "Escape", keyCode: 27 },
  backspace: { key: "Backspace", code: "Backspace", keyCode: 8 },
  delete: { key: "Delete", code: "Delete", keyCode: 46 },
  space: { key: " ", code: "Space", keyCode: 32, text: " " },
  arrowup: { key: "ArrowUp", code: "ArrowUp", keyCode: 38 },
  arrowdown: { key: "ArrowDown", code: "ArrowDown", keyCode: 40 },
  arrowleft: { key: "ArrowLeft", code: "ArrowLeft", keyCode: 37 },
  arrowright: { key: "ArrowRight", code: "ArrowRight", keyCode: 39 },
  home: { key: "Home", code: "Home", keyCode: 36 },
  end: { key: "End", code: "End", keyCode: 35 },
  pageup: { key: "PageUp", code: "PageUp", keyCode: 33 },
  pagedown: { key: "PageDown", code: "PageDown", keyCode: 34 },
};

export async function pressKey(dbg: Debugger, combo: string): Promise<void> {
  await attachCdp(dbg);
  const parts = combo.split("+").map((part) => part.trim()).filter(Boolean);
  const mainToken = parts.pop();
  if (!mainToken) throw new Error("按键名称不能为空");

  let modifiers = 0;
  for (const mod of parts) {
    const lower = mod.toLowerCase();
    if (lower === "alt" || lower === "option") modifiers |= 1;
    else if (lower === "ctrl" || lower === "control") modifiers |= 2;
    else if (lower === "meta" || lower === "cmd" || lower === "command") modifiers |= 4;
    else if (lower === "shift") modifiers |= 8;
  }

  const def = KEY_DEFS[mainToken.toLowerCase()];
  const key = def?.key ?? mainToken;
  const code = def?.code ?? (mainToken.length === 1 ? `Key${mainToken.toUpperCase()}` : mainToken);
  const windowsVirtualKeyCode =
    def?.keyCode ?? (mainToken.length === 1 ? mainToken.toUpperCase().charCodeAt(0) : 0);

  await dbg.sendCommand("Input.dispatchKeyEvent", {
    type: def?.text && modifiers === 0 ? "keyDown" : "rawKeyDown",
    key,
    code,
    windowsVirtualKeyCode,
    nativeVirtualKeyCode: windowsVirtualKeyCode,
    modifiers,
    ...(def?.text && modifiers === 0 ? { text: def.text, unmodifiedText: def.text } : {}),
  });
  await dbg.sendCommand("Input.dispatchKeyEvent", {
    type: "keyUp",
    key,
    code,
    windowsVirtualKeyCode,
    nativeVirtualKeyCode: windowsVirtualKeyCode,
    modifiers,
  });
}

export async function typeTarget(
  dbg: Debugger,
  refs: Map<string, number>,
  target: TargetLocator & { text: string; clear?: boolean | undefined; submit?: boolean | undefined },
): Promise<void> {
  const { backendNodeId, nodeId } = await resolveTargetCenter(dbg, refs, target);
  const params = backendNodeId ? { backendNodeId } : { nodeId };
  await dbg.sendCommand("DOM.focus", params).catch(async () => {
    await clickTarget(dbg, refs, target);
  });

  if (target.clear) {
    const remote = (await dbg.sendCommand("DOM.resolveNode", params)) as {
      object?: { objectId?: string };
    };
    if (remote.object?.objectId) {
      await dbg.sendCommand("Runtime.callFunctionOn", {
        objectId: remote.object.objectId,
        functionDeclaration: `function() {
          this.focus();
          if ("value" in this) {
            this.value = "";
            this.dispatchEvent(new Event("input", { bubbles: true }));
          } else if (this.isContentEditable) {
            this.textContent = "";
          }
        }`,
      });
    }
  }

  if (target.text) {
    await dbg.sendCommand("Input.insertText", { text: target.text });
  }
  if (target.submit) {
    await pressKey(dbg, "Enter");
  }
}

export async function scrollPage(
  dbg: Debugger,
  options: { deltaX?: number | undefined; deltaY?: number | undefined; x?: number | undefined; y?: number | undefined } = {},
): Promise<void> {
  await attachCdp(dbg);
  const x = options.x ?? 200;
  const y = options.y ?? 200;
  const deltaX = options.deltaX ?? 0;
  const deltaY = options.deltaY ?? 480;
  await dbg.sendCommand("Input.dispatchMouseEvent", {
    type: "mouseWheel",
    x,
    y,
    deltaX,
    deltaY,
  });
}

export async function selectOption(
  dbg: Debugger,
  refs: Map<string, number>,
  target: TargetLocator & { value: string },
): Promise<string> {
  const resolved = await resolveBackendNodeId(dbg, refs, target);
  const params = resolved.backendNodeId
    ? { backendNodeId: resolved.backendNodeId }
    : { nodeId: resolved.nodeId };
  const remote = (await dbg.sendCommand("DOM.resolveNode", params)) as {
    object?: { objectId?: string };
  };
  const objectId = remote.object?.objectId;
  if (!objectId) throw new Error("无法解析下拉框元素");

  const result = (await dbg.sendCommand("Runtime.callFunctionOn", {
    objectId,
    arguments: [{ value: target.value }],
    functionDeclaration: `function(targetValue) {
      if (!(this instanceof HTMLSelectElement)) throw new Error("目标不是 <select> 元素");
      const option = Array.from(this.options).find(o => o.value === targetValue || o.text.trim() === targetValue);
      if (!option) throw new Error("未找到匹配的选项: " + targetValue);
      this.value = option.value;
      this.dispatchEvent(new Event("input", { bubbles: true }));
      this.dispatchEvent(new Event("change", { bubbles: true }));
      return option.value;
    }`,
    returnByValue: true,
  })) as { result?: { value?: string }; exceptionDetails?: { text?: string } };

  if (result.exceptionDetails) {
    throw new Error(result.exceptionDetails.text ?? "选择下拉项失败");
  }
  return result.result?.value ?? target.value;
}

export async function waitForCondition(
  dbg: Debugger,
  options: { text?: string | undefined; selector?: string | undefined; urlIncludes?: string | undefined; ms?: number | undefined; timeoutMs?: number | undefined },
  getCurrentUrl: () => string,
): Promise<{ matched: boolean; url: string }> {
  await attachCdp(dbg);
  if (options.ms && !options.text && !options.selector && !options.urlIncludes) {
    const delay = Math.max(0, Math.min(30_000, options.ms));
    await new Promise((resolve) => setTimeout(resolve, delay));
    return { matched: true, url: getCurrentUrl() };
  }

  const timeoutMs = Math.max(200, Math.min(30_000, options.timeoutMs ?? 10_000));
  const deadline = Date.now() + timeoutMs;

  while (Date.now() <= deadline) {
    const url = getCurrentUrl();
    let ok = true;
    if (options.urlIncludes && !url.includes(options.urlIncludes)) ok = false;
    if (ok && options.selector) {
      const check = (await dbg.sendCommand("Runtime.evaluate", {
        expression: `Boolean(document.querySelector(${JSON.stringify(options.selector)}))`,
        returnByValue: true,
      })) as { result?: { value?: boolean } };
      if (!check.result?.value) ok = false;
    }
    if (ok && options.text) {
      const check = (await dbg.sendCommand("Runtime.evaluate", {
        expression: `Boolean(document.body && document.body.innerText.includes(${JSON.stringify(options.text)}))`,
        returnByValue: true,
      })) as { result?: { value?: boolean } };
      if (!check.result?.value) ok = false;
    }
    if (ok) return { matched: true, url };
    await new Promise((resolve) => setTimeout(resolve, 150));
  }

  throw new Error(`等待页面条件超时 (${timeoutMs}ms)`);
}

export async function captureScreenshot(dbg: Debugger): Promise<{ dataBase64: string; mimeType: "image/png" }> {
  await attachCdp(dbg);
  const { data } = (await dbg.sendCommand("Page.captureScreenshot", {
    format: "png",
  })) as { data: string };
  return { dataBase64: data, mimeType: "image/png" };
}

export async function evaluateJs(dbg: Debugger, expression: string): Promise<unknown> {
  await attachCdp(dbg);
  const response = (await dbg.sendCommand("Runtime.evaluate", {
    expression,
    awaitPromise: true,
    returnByValue: true,
  })) as {
    result?: { value?: unknown; description?: string; type?: string };
    exceptionDetails?: { text?: string; exception?: { description?: string } };
  };
  if (response.exceptionDetails) {
    throw new Error(
      response.exceptionDetails.exception?.description ||
        response.exceptionDetails.text ||
        "JS 执行异常",
    );
  }
  return response.result?.value !== undefined
    ? response.result.value
    : response.result?.description ?? null;
}
