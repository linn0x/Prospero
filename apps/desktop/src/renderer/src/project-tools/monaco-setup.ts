/// <reference types="vite/client" />
import * as monaco from "monaco-editor";
import EditorWorker from "monaco-editor/editor/editor.worker?worker";
import JsonWorker from "monaco-editor/language/json/json.worker?worker";
import CssWorker from "monaco-editor/language/css/css.worker?worker";
import HtmlWorker from "monaco-editor/language/html/html.worker?worker";
import TsWorker from "monaco-editor/language/typescript/ts.worker?worker";

let initialized = false;

export function ensureMonacoSetup(): void {
  if (initialized) return;
  initialized = true;

  const globalScope = self as unknown as {
    MonacoEnvironment?: { getWorker: (_moduleId: string, label: string) => Worker };
  };

  globalScope.MonacoEnvironment = {
    getWorker(_moduleId: string, label: string): Worker {
      if (label === "json") return new JsonWorker();
      if (label === "css" || label === "scss" || label === "less") return new CssWorker();
      if (label === "html" || label === "handlebars" || label === "razor") return new HtmlWorker();
      if (label === "typescript" || label === "javascript") return new TsWorker();
      return new EditorWorker();
    },
  };

  monaco.editor.defineTheme("prospero-dark", {
    base: "vs-dark",
    inherit: true,
    rules: [],
    colors: {
      "editor.background": "#14161b",
      "editorGutter.background": "#14161b",
      "editorLineNumber.foreground": "#5d6575",
      "editorLineNumber.activeForeground": "#c9d1df",
      "editor.selectionBackground": "#2c416680",
      "editor.lineHighlightBackground": "#1c2028",
      "diffEditor.insertedTextBackground": "#1b4b3248",
      "diffEditor.removedTextBackground": "#62222948",
    },
  });

  monaco.editor.defineTheme("prospero-light", {
    base: "vs",
    inherit: true,
    rules: [],
    colors: {
      "editor.background": "#fafbfd",
      "editorGutter.background": "#fafbfd",
      "editorLineNumber.foreground": "#8c95a5",
      "editorLineNumber.activeForeground": "#1f2430",
      "editor.selectionBackground": "#bfdbfe88",
      "editor.lineHighlightBackground": "#f1f4f9",
      "diffEditor.insertedTextBackground": "#dcfce7aa",
      "diffEditor.removedTextBackground": "#fee2e2aa",
    },
  });
}

export function resolveMonacoTheme(): "prospero-dark" | "prospero-light" {
  if (typeof document !== "undefined") {
    const root = document.documentElement;
    if (root.classList.contains("dark") || root.dataset["theme"] === "dark") {
      return "prospero-dark";
    }
    if (root.classList.contains("light") || root.dataset["theme"] === "light") {
      return "prospero-light";
    }
  }
  if (typeof window !== "undefined" && window.matchMedia?.("(prefers-color-scheme: dark)").matches) {
    return "prospero-dark";
  }
  return "prospero-light";
}

export function resolveMonacoFontFamily(): string {
  if (typeof document !== "undefined") {
    const resolved = getComputedStyle(document.documentElement)
      .getPropertyValue("--ui-font-mono")
      .trim();
    if (resolved) return resolved;
  }
  return 'ui-monospace, "SFMono-Regular", Menlo, Monaco, Consolas, monospace';
}
