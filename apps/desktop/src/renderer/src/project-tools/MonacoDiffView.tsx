import { useEffect, useRef } from "react";
import * as monaco from "monaco-editor";
import { ensureMonacoSetup, resolveMonacoFontFamily, resolveMonacoTheme } from "./monaco-setup";
import { monacoLanguage } from "./tool-state";

export function MonacoDiffView({
  path,
  original,
  modified,
  sideBySide = true,
  wordWrap = false,
}: {
  path: string;
  original: string;
  modified: string;
  sideBySide?: boolean;
  wordWrap?: boolean;
}) {
  const hostRef = useRef<HTMLDivElement>(null);
  const diffRef = useRef<monaco.editor.IStandaloneDiffEditor | null>(null);
  const modelsRef = useRef<{
    original: monaco.editor.ITextModel;
    modified: monaco.editor.ITextModel;
  } | null>(null);

  useEffect(() => {
    const host = hostRef.current;
    if (!host) return;
    ensureMonacoSetup();

    const language = monacoLanguage(path);
    const originalModel = monaco.editor.createModel(original, language);
    const modifiedModel = monaco.editor.createModel(modified, language);
    modelsRef.current = { original: originalModel, modified: modifiedModel };

    const diffEditor = monaco.editor.createDiffEditor(host, {
      theme: resolveMonacoTheme(),
      automaticLayout: true,
      editContext: false,
      readOnly: true,
      renderSideBySide: sideBySide,
      wordWrap: wordWrap ? "on" : "off",
      fontSize: 12.5,
      lineHeight: 20,
      fontFamily: resolveMonacoFontFamily(),
      scrollBeyondLastLine: false,
      minimap: { enabled: false },
    });
    diffEditor.setModel({ original: originalModel, modified: modifiedModel });
    diffRef.current = diffEditor;

    const syncTheme = () => {
      monaco.editor.setTheme(resolveMonacoTheme());
    };
    const observer = new MutationObserver(syncTheme);
    observer.observe(document.documentElement, {
      attributes: true,
      attributeFilter: ["class", "data-theme"],
    });
    const media = window.matchMedia?.("(prefers-color-scheme: dark)");
    media?.addEventListener("change", syncTheme);

    return () => {
      media?.removeEventListener("change", syncTheme);
      observer.disconnect();
      diffEditor.dispose();
      originalModel.dispose();
      modifiedModel.dispose();
      diffRef.current = null;
      modelsRef.current = null;
    };
  }, [path]);

  useEffect(() => {
    const models = modelsRef.current;
    if (!models) return;
    if (models.original.getValue() !== original) models.original.setValue(original);
    if (models.modified.getValue() !== modified) models.modified.setValue(modified);
  }, [original, modified]);

  useEffect(() => {
    diffRef.current?.updateOptions({
      renderSideBySide: sideBySide,
      wordWrap: wordWrap ? "on" : "off",
    });
  }, [sideBySide, wordWrap]);

  return <div ref={hostRef} className="project-monaco-host" data-slot="project-diff-editor" />;
}
