import { useEffect, useRef } from "react";
import * as monaco from "monaco-editor";
import { ensureMonacoSetup, resolveMonacoFontFamily, resolveMonacoTheme } from "./monaco-setup";
import { monacoLanguage } from "./tool-state";

export function MonacoCodeEditor({
  path,
  value,
  line = 0,
  readOnly = false,
  wordWrap = false,
  minimap = true,
  onChange,
  onSave,
  onCursorChange,
}: {
  path: string;
  value: string;
  line?: number;
  readOnly?: boolean;
  wordWrap?: boolean;
  minimap?: boolean;
  onChange: (next: string) => void;
  onSave?: () => void;
  onCursorChange?: (pos: { line: number; column: number }) => void;
}) {
  const hostRef = useRef<HTMLDivElement>(null);
  const editorRef = useRef<monaco.editor.IStandaloneCodeEditor | null>(null);
  const modelRef = useRef<monaco.editor.ITextModel | null>(null);
  const decorationsRef = useRef<monaco.editor.IEditorDecorationsCollection | null>(null);
  const suppressingRef = useRef(false);
  const callbacksRef = useRef({ onChange, onSave, onCursorChange });
  callbacksRef.current = { onChange, onSave, onCursorChange };

  useEffect(() => {
    const host = hostRef.current;
    if (!host) return;
    ensureMonacoSetup();

    const language = monacoLanguage(path);
    const model = monaco.editor.createModel(value, language);
    modelRef.current = model;

    const editor = monaco.editor.create(host, {
      model,
      theme: resolveMonacoTheme(),
      automaticLayout: true,
      editContext: false,
      readOnly,
      wordWrap: wordWrap ? "on" : "off",
      minimap: { enabled: minimap },
      fontSize: 12.5,
      lineHeight: 20,
      fontFamily: resolveMonacoFontFamily(),
      tabSize: 2,
      insertSpaces: true,
      smoothScrolling: true,
      scrollBeyondLastLine: false,
      folding: true,
      bracketPairColorization: { enabled: true },
      renderWhitespace: "selection",
      padding: { top: 10, bottom: 16 },
    });
    editorRef.current = editor;
    decorationsRef.current = editor.createDecorationsCollection([]);

    editor.addAction({
      id: "prospero-save-file",
      label: "Save File",
      keybindings: [monaco.KeyMod.CtrlCmd | monaco.KeyCode.KeyS],
      run: () => {
        callbacksRef.current.onSave?.();
      },
    });

    const changeDisposable = editor.onDidChangeModelContent(() => {
      if (suppressingRef.current) return;
      callbacksRef.current.onChange(model.getValue());
    });

    const cursorDisposable = editor.onDidChangeCursorPosition((event) => {
      callbacksRef.current.onCursorChange?.({
        line: event.position.lineNumber,
        column: event.position.column,
      });
    });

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
      cursorDisposable.dispose();
      changeDisposable.dispose();
      decorationsRef.current?.clear();
      editor.dispose();
      model.dispose();
      editorRef.current = null;
      modelRef.current = null;
      decorationsRef.current = null;
    };
  }, [path]);

  useEffect(() => {
    const model = modelRef.current;
    if (!model || model.getValue() === value) return;
    suppressingRef.current = true;
    try {
      const editor = editorRef.current;
      const selection = editor?.getSelection();
      model.setValue(value);
      if (editor && selection) {
        editor.setSelection(selection);
      }
    } finally {
      suppressingRef.current = false;
    }
  }, [value]);

  useEffect(() => {
    editorRef.current?.updateOptions({
      readOnly,
      wordWrap: wordWrap ? "on" : "off",
      minimap: { enabled: minimap },
    });
  }, [readOnly, wordWrap, minimap]);

  useEffect(() => {
    const editor = editorRef.current;
    const decorations = decorationsRef.current;
    if (!editor || !decorations) return;
    if (line > 0) {
      editor.revealLineInCenter(line);
      editor.setPosition({ lineNumber: line, column: 1 });
      decorations.set([
        {
          range: new monaco.Range(line, 1, line, 1),
          options: {
            isWholeLine: true,
            className: "prospero-monaco-target-line",
          },
        },
      ]);
    } else {
      decorations.clear();
    }
  }, [line, path]);

  return <div ref={hostRef} className="project-monaco-host" data-slot="project-code-editor" />;
}
