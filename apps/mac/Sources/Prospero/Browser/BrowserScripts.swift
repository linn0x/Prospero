/// Scripts the browser adds to pages.
enum BrowserScripts {
  /// Runs in a world of its own that the page cannot see or change. Element
  /// handles from a snapshot are kept here and end with the document.
  static let tools = #"""
  globalThis.prospero = (() => {
    const interactive = new Set("button link textbox searchbox combobox listbox option checkbox radio switch tab menuitem menuitemcheckbox menuitemradio slider spinbutton treeitem".split(" "));
    const named = new Set("button link heading option cell gridcell checkbox radio switch tab menuitem menuitemcheckbox menuitemradio treeitem columnheader rowheader tooltip".split(" "));
    const byTag = { button: "button", textarea: "textbox", option: "option", nav: "navigation", main: "main", aside: "complementary", ul: "list", ol: "list",
      li: "listitem", table: "table", tr: "row", td: "cell", th: "columnheader", dialog: "dialog", summary: "button", p: "paragraph", fieldset: "group", details: "group",
      progress: "progressbar", meter: "meter", article: "article", header: "banner", footer: "contentinfo", form: "form", section: "region", iframe: "iframe",
      h1: "heading", h2: "heading", h3: "heading", h4: "heading", h5: "heading", h6: "heading", output: "status", video: "video", audio: "audio", canvas: "canvas" };
    const byInput = { button: "button", submit: "button", reset: "button", image: "button", checkbox: "checkbox", radio: "radio", range: "slider", number: "spinbutton", search: "searchbox", file: "button", color: "button" };
    const clean = text => (text || "").replace(/\s+/g, " ").trim();
    let refs = new Map(), address = "";

    const role = el => {
      const own = clean(el.getAttribute("role")).split(" ")[0];
      if (own) return own === "presentation" ? "none" : own;
      const tag = el.localName;
      if (tag === "a" || tag === "area") return el.hasAttribute("href") ? "link" : "generic";
      if (tag === "input") return byInput[el.type] || (el.hasAttribute("list") ? "combobox" : "textbox");
      if (tag === "select") return el.multiple || el.size > 1 ? "listbox" : "combobox";
      if (tag === "img") return el.getAttribute("alt") === "" ? "none" : "image";
      if (tag === "svg") return "image";
      if (el.isContentEditable && !el.parentElement?.isContentEditable) return "textbox";
      return byTag[tag] || "generic";
    };
    const hidden = el => {
      if (el.localName === "option" || el.localName === "optgroup") return el.hidden;
      if (el.getAttribute("aria-hidden") === "true" || el.inert) return true;
      const style = el.ownerDocument.defaultView?.getComputedStyle(el);
      return !style || style.display === "none" || (style.visibility !== "visible" && style.display !== "contents");
    };
    const children = node => {
      if (node.shadowRoot) return node.shadowRoot.childNodes;
      if (node.localName === "slot") { const given = node.assignedNodes({ flatten: true }); if (given.length) return given; }
      return node.childNodes;
    };
    const textOf = node => {
      if (node.nodeType === 3) return node.data;
      if (node.nodeType !== 1 || /^(script|style|noscript|template)$/.test(node.localName) || hidden(node)) return "";
      const label = node.getAttribute("aria-label") || (node.localName === "img" ? node.alt : "");
      return label ? ` ${label} ` : Array.from(children(node), textOf).join(node.localName === "br" ? " " : "");
    };
    const name = (el, kind) => {
      const by = (el.getAttribute("aria-labelledby") || "").split(/\s+/).filter(Boolean).map(id => el.getRootNode().getElementById?.(id)).filter(Boolean);
      const button = el.localName === "input" && byInput[el.type] === "button";
      return clean(by.map(textOf).join(" ")) || clean(el.getAttribute("aria-label")) || clean(Array.from(el.labels || [], textOf).join(" ")) || clean(button ? el.value : "")
        || clean(el.getAttribute("alt")) || (named.has(kind) ? clean(textOf(el)) : "") || clean(el.localName === "svg" ? el.querySelector("title")?.textContent : "")
        || clean(el.localName === "fieldset" ? el.querySelector("legend")?.textContent : "") || clean(el.getAttribute("title")) || clean(el.getAttribute("placeholder"));
    };
    const value = el => {
      if (el.localName === "input") {
        if (["checkbox", "radio", "button", "submit", "reset", "image"].includes(el.type)) return "";
        return el.type === "password" ? "•".repeat(el.value.length) : clean(el.value);
      }
      if (el.localName === "textarea") return clean(el.value);
      if (el.localName === "select") return clean(Array.from(el.selectedOptions, o => o.text).join(", "));
      if (el.isContentEditable && role(el) === "textbox") return clean(Array.from(children(el), textOf).join(""));
      return clean(el.getAttribute("aria-valuetext") || el.getAttribute("aria-valuenow"));
    };
    const state = el => {
      const out = [], flag = key => el.getAttribute("aria-" + key);
      const checked = el.indeterminate ? "mixed" : el.type === "checkbox" || el.type === "radio" ? el.checked && "true" : flag("checked") || flag("pressed");
      if (checked && checked !== "false") out.push("checked=" + checked);
      if (el.matches(":disabled") || flag("disabled") === "true") out.push("disabled");
      if (flag("expanded") === "true" || el.localName === "summary" && el.parentElement?.open) out.push("expanded");
      if (flag("selected") === "true" || el.localName === "option" && el.selected) out.push("selected");
      return out;
    };

    const snapshot = (onlyInteractive, most) => {
      refs = new Map(); address = location.href;
      const lines = []; let cut = false;
      const add = (depth, node, kind, label, more = []) => {
        const ref = "e" + (refs.size + 1); refs.set(ref, node);
        lines.push("  ".repeat(Math.min(depth, 8)) + "- " + [kind, `[ref=${ref}]`, ...(label ? [JSON.stringify(label.slice(0, 140))] : []), ...more].join(" "));
      };
      const visit = (node, depth, above) => {
        if (lines.length >= most) { cut = true; return; }
        if (node.nodeType === 3) {
          const text = clean(node.data);
          if (text && !onlyInteractive && !above.includes(text)) add(depth, node, "StaticText", text);
          return;
        }
        if (node.nodeType !== 1 || /^(script|style|noscript|template|head)$/.test(node.localName) || hidden(node)) return;
        const kind = role(node), label = name(node, kind), held = value(node), focusable = node.tabIndex >= 0 && kind !== "iframe" && node !== node.ownerDocument.body;
        const active = interactive.has(kind) || focusable;
        let next = depth, inside = above;
        if (kind !== "none" && (kind !== "generic" || active) && (onlyInteractive ? active : active || label || held)) {
          const states = state(node);
          add(depth, node, kind, label, [...(held && held !== label ? [`value=${JSON.stringify(held.slice(0, 120))}`] : []), ...(states.length ? [`(${states.join(", ")})`] : [])]);
          next += 1;
          if (label) inside = label;
        }
        if (node.localName === "svg" || kind === "textbox" || kind === "searchbox") return;
        if (node.localName === "iframe") {
          let inner = null; try { inner = node.contentDocument; } catch {}
          if (inner?.body) visit(inner.body, next, "");
          else if (!onlyInteractive) add(next, node, "iframe", node.src, ["(another site, contents not available)"]);
          return;
        }
        if (node.localName === "select" && node.options.length > 60) return;
        for (const child of children(node)) visit(child, next, inside);
      };
      if (document.body) visit(document.body, 0, "");
      return { text: lines.join("\n") + (cut ? "\n… more elements; raise maxNodes to see them" : ""), count: lines.length };
    };

    const find = (ref, selector) => {
      if (ref) {
        const el = refs.get(ref);
        if (!el || address !== location.href || !el.isConnected) throw new Error(`未找到元素引用 ${ref}，请先重新执行 browser snapshot`);
        return el.nodeType === 3 ? el.parentElement : el;
      }
      if (!selector) throw new Error("必须提供 ref 或 selector");
      const el = document.querySelector(selector);
      if (!el) throw new Error(`未匹配到选择器元素: ${selector}`);
      return el;
    };
    const point = (ref, selector) => {
      const el = find(ref, selector);
      el.scrollIntoView({ block: "center", inline: "center", behavior: "instant" });
      const boxes = Array.from(el.getClientRects()).sort((a, b) => b.width * b.height - a.width * a.height), box = boxes[0];
      if (!box || box.width === 0 || box.height === 0) throw new Error("目标元素当前不可见或尺寸为 0");
      let x = box.left + box.width / 2, y = box.top + box.height / 2;
      let top = el.getRootNode().elementFromPoint?.(x, y), cover = "";
      if (top && !el.contains(top) && !top.contains(el) && !Array.from(el.labels || []).some(l => l.contains(top))) cover = top.localName + (top.id ? "#" + top.id : "");
      for (let view = el.ownerDocument.defaultView; view !== window;) {
        const frame = view.frameElement, outer = frame.getBoundingClientRect();
        x += outer.left + frame.clientLeft; y += outer.top + frame.clientTop; view = frame.ownerDocument.defaultView;
      }
      return { x, y, cover };
    };
    const focus = (ref, selector, clear) => {
      const el = find(ref, selector), doc = el.ownerDocument;
      el.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" });
      el.focus({ preventScroll: true });
      if (el.getRootNode().activeElement !== el) return false;
      if (el.isContentEditable) { const s = doc.getSelection(); s.selectAllChildren(el); if (!clear) s.collapseToEnd(); }
      else if (clear) el.select?.();
      else if (el.setSelectionRange) { try { el.setSelectionRange(el.value.length, el.value.length); } catch {} }
      if (clear) doc.execCommand("delete");
      return true;
    };
    const select = (ref, selector, wanted) => {
      const el = find(ref, selector);
      if (el.localName !== "select") throw new Error("目标不是 <select> 元素");
      const option = Array.from(el.options).find(o => o.value === wanted || o.text.trim() === wanted);
      if (!option) throw new Error("未找到匹配的选项: " + wanted);
      el.value = option.value;
      for (const type of ["input", "change"]) el.dispatchEvent(new Event(type, { bubbles: true }));
      return option.value;
    };
    const has = (text, selector) => (!selector || !!document.querySelector(selector)) && (!text || !!document.body?.innerText.includes(text));
    return { snapshot, point, focus, select, has };
  })();
  """#

  /// Runs in the page's own world, before its scripts, to report what WebKit
  /// has no public API for: console output, script errors and requests.
  static let telemetry = #"""
  (() => {
    const handler = window.webkit?.messageHandlers?.prosperoTelemetry;
    if (!handler) return;
    const send = handler.postMessage.bind(handler), post = message => { try { send(message); } catch {} };
    const show = value => {
      if (typeof value === "string") return value;
      if (value instanceof Error) return value.stack ? `${value}\n${value.stack}` : String(value);
      if (value && typeof value === "object") { try { return JSON.stringify(value) ?? String(value); } catch {} }
      return String(value);
    };
    const log = (level, values) => post({ kind: "console", level, text: values.map(show).join(" ").slice(0, 2000) });
    for (const level of ["log", "info", "warn", "error", "debug"]) {
      const original = console[level];
      console[level] = function (...values) { log(level, values); return original.apply(this, values); };
    }
    const assert = console.assert;
    console.assert = function (ok, ...values) { if (!ok) log("error", ["Assertion failed", ...values]); return assert.call(this, ok, ...values); };
    addEventListener("error", event => {
      if (event instanceof ErrorEvent) post({ kind: "console", level: "error", text: (event.error ? show(event.error) : event.message).slice(0, 2000), url: event.filename, line: event.lineno });
      else if (event.target instanceof Element) { const url = event.target.currentSrc || event.target.src || event.target.href; if (url) post({ kind: "request", method: "GET", type: event.target.localName, url: String(url), failed: true, error: "Failed to load" }); }
    }, true);
    addEventListener("unhandledrejection", event => log("error", ["Unhandled promise rejection:", event.reason]));
    const full = url => { try { return new URL(url, document.baseURI).href; } catch { return String(url); } };
    const fetched = window.fetch;
    window.fetch = function (input, init) {
      const start = performance.now(), result = fetched.apply(this, arguments);
      const url = full(input instanceof Request ? input.url : input), method = String(init?.method || (input instanceof Request ? input.method : "GET")).toUpperCase();
      const done = more => post({ kind: "request", type: "fetch", method, url, ms: performance.now() - start, ...more });
      result.then(r => done({ status: r.status, statusText: r.statusText }), e => done({ failed: true, error: String(e) }));
      return result;
    };
    const open = XMLHttpRequest.prototype.open, sendX = XMLHttpRequest.prototype.send, calls = new WeakMap();
    XMLHttpRequest.prototype.open = function (method, url) { calls.set(this, { method: String(method).toUpperCase(), url: full(url) }); return open.apply(this, arguments); };
    XMLHttpRequest.prototype.send = function () {
      const call = calls.get(this), start = performance.now();
      if (call) this.addEventListener("loadend", () => post({ kind: "request", type: "xhr", ...call, ms: performance.now() - start,
        ...(this.status ? { status: this.status, statusText: this.statusText } : { failed: true, error: "Failed" }) }), { once: true });
      return sendX.apply(this, arguments);
    };
    try {
      new PerformanceObserver(list => {
        for (const e of list.getEntries()) if (e.initiatorType !== "fetch" && e.initiatorType !== "xmlhttprequest")
          post({ kind: "request", method: "GET", type: e.initiatorType, url: e.name, ms: e.duration, ...(e.responseStatus ? { status: e.responseStatus } : {}) });
      }).observe({ type: "resource", buffered: true });
    } catch {}
  })();
  """#
}
