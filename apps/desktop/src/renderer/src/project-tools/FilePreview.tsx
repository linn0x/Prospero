import { lazy, Suspense, useEffect, useMemo, useRef, useState } from "react";
import { Columns2, Copy, Eye, FileQuestion, Map, Pencil, RefreshCw, Save, WrapText } from "lucide-react";
import type { FilePreview as Preview, ProjectDiffContents } from "../../../shared/project-tools";
import { Alert, AlertDescription } from "../components/ui/alert";
import { Button } from "../components/ui/button";
import { Empty, EmptyDescription, EmptyHeader, EmptyMedia, EmptyTitle } from "../components/ui/empty";
import { Spinner } from "../components/ui/spinner";
import { ToggleGroup, ToggleGroupItem } from "../components/ui/toggle-group";
import { MarkdownContent } from "../chat/MarkdownContent";
import { useLocale } from "../locale";
import { cn } from "../lib/utils";
import { reportError } from "../state";
import { formatSize, monacoLanguage, type PreviewTab } from "./tool-state";

const MonacoCodeEditor = lazy(() => import("./MonacoCodeEditor").then((m) => ({ default: m.MonacoCodeEditor })));
const MonacoDiffView = lazy(() => import("./MonacoDiffView").then((m) => ({ default: m.MonacoDiffView })));

function UnifiedFallbackView({ value, line }: { value: string; line: number }) {
  const lines = useMemo(() => value.split("\n"), [value]);
  return (
    <div className="project-source-scroll">
      <div className="project-source-lines">
        {lines.map((text, index) => (
          <div
            data-line={index + 1}
            key={index}
            className={cn(
              "project-source-line",
              line === index + 1 && "is-target",
              text.startsWith("@@")
                ? "is-hunk"
                : text.startsWith("+") && !text.startsWith("+++")
                  ? "is-added"
                  : text.startsWith("-") && !text.startsWith("---")
                    ? "is-removed"
                    : "",
            )}
          >
            <span aria-hidden="true">{index + 1}</span>
            <code>{text || " "}</code>
          </div>
        ))}
      </div>
    </div>
  );
}

export function FilePreview({
  root,
  tab,
  active,
  revision,
  onDirty,
  onRefresh,
  explorerToggle,
}: {
  root: string;
  tab: PreviewTab;
  active: boolean;
  revision: number;
  onDirty: (id: string, dirty: boolean) => void;
  onRefresh: () => void;
  explorerToggle?: import("react").ReactNode;
}) {
  const { t } = useLocale();
  const [preview, setPreview] = useState<Preview>();
  const [diffText, setDiffText] = useState("");
  const [diffContents, setDiffContents] = useState<ProjectDiffContents>();
  const [draft, setDraft] = useState("");
  const [markdownMode, setMarkdownMode] = useState<"edit" | "preview">(() => (tab.line > 0 ? "edit" : "preview"));
  const [wrap, setWrap] = useState(false);
  const [minimap, setMinimap] = useState(true);
  const [sideBySide, setSideBySide] = useState(true);
  const [cursor, setCursor] = useState<{ line: number; column: number }>({ line: tab.line || 1, column: 1 });
  const [diskChanged, setDiskChanged] = useState(false);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string>();
  const [notice, setNotice] = useState("");
  const [reload, setReload] = useState(0);
  const savingRef = useRef(false);

  const dirty = preview?.kind === "text" && draft !== preview.content;
  const dirtyRef = useRef(dirty);
  dirtyRef.current = dirty;
  const previewVersionRef = useRef<string | undefined>(undefined);
  previewVersionRef.current = preview?.version;
  const loadedKeyRef = useRef("");

  useEffect(() => {
    if (tab.line > 0) {
      setMarkdownMode("edit");
      setCursor({ line: tab.line, column: 1 });
    }
  }, [tab]);

  useEffect(() => {
    onDirty(tab.id, dirty);
  }, [tab.id, dirty, onDirty]);

  useEffect(() => {
    let current = true;
    const loadKey = `${root}\0${tab.id}\0${reload}`;
    const isSilentRefresh = loadedKeyRef.current === loadKey;

    if (tab.kind === "file" && dirtyRef.current) {
      void window.prospero
        .readProjectFile(root, tab.path)
        .then((latest) => {
          if (current && previewVersionRef.current && latest.version !== previewVersionRef.current) {
            setDiskChanged(true);
          }
        })
        .catch(() => undefined);
      return () => {
        current = false;
      };
    }

    if (isSilentRefresh) {
      if (tab.kind === "diff") {
        void Promise.all([
          window.prospero.getProjectDiffContents(root, tab.path, tab.staged).catch(() => undefined),
          window.prospero.getProjectDiff(root, tab.path, tab.staged),
        ])
          .then(([contents, patch]) => {
            if (!current) return;
            setDiffContents(contents);
            setDiffText(patch);
          })
          .catch(() => undefined);
      } else {
        void window.prospero
          .readProjectFile(root, tab.path)
          .then((latest) => {
            if (!current) return;
            if (previewVersionRef.current && latest.version === previewVersionRef.current) return;
            if (dirtyRef.current) {
              setDiskChanged(true);
              return;
            }
            setPreview(latest);
            setDraft(latest.content);
            setDiskChanged(false);
          })
          .catch(() => undefined);
      }
      return () => {
        current = false;
      };
    }

    setLoading(true);
    setError(undefined);
    setDiskChanged(false);

    const read =
      tab.kind === "diff"
        ? Promise.all([
            window.prospero.getProjectDiffContents(root, tab.path, tab.staged).catch(() => undefined),
            window.prospero.getProjectDiff(root, tab.path, tab.staged),
          ]).then(([contents, patch]) => {
            if (!current) return;
            loadedKeyRef.current = loadKey;
            setDiffContents(contents);
            setDiffText(patch);
          })
        : window.prospero.readProjectFile(root, tab.path).then((value) => {
            if (!current) return;
            loadedKeyRef.current = loadKey;
            setPreview(value);
            setDraft(value.content);
          });

    void read
      .catch((reason) => {
        if (current) setError(reportError(reason));
      })
      .finally(() => {
        if (current) setLoading(false);
      });
    return () => {
      current = false;
    };
  }, [root, tab.id, tab.kind, tab.path, tab.staged, reload, revision]);

  const forceReload = (): void => {
    setDiskChanged(false);
    dirtyRef.current = false;
    setLoading(true);
    setError(undefined);
    void window.prospero
      .readProjectFile(root, tab.path)
      .then((value) => {
        setPreview(value);
        setDraft(value.content);
        setNotice(t("已从磁盘重新加载", "Reloaded from disk"));
      })
      .catch((reason) => setError(reportError(reason)))
      .finally(() => setLoading(false));
  };

  const save = async (): Promise<void> => {
    if (!preview || !dirty || savingRef.current) return;
    savingRef.current = true;
    setSaving(true);
    setError(undefined);
    setNotice("");
    const content = draft;
    try {
      await window.prospero.mutateProjectFile(root, {
        kind: "save",
        path: tab.path,
        content,
        version: preview.version,
      });
      const value = await window.prospero.readProjectFile(root, tab.path);
      setPreview(value);
      setDiskChanged(false);
      setNotice(t("已保存", "Saved"));
      onRefresh();
    } catch (reason) {
      setError(reportError(reason));
    } finally {
      savingRef.current = false;
      setSaving(false);
    }
  };

  const saveRef = useRef(save);
  saveRef.current = save;

  useEffect(() => {
    if (!active) return;
    const key = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return;
      if ((window.prospero.platform === "darwin" ? event.metaKey : event.ctrlKey) && event.key.toLowerCase() === "s") {
        event.preventDefault();
        void saveRef.current();
      }
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  }, [active]);

  const markdown = /\.(md|mdx|markdown)$/i.test(tab.path);
  const content = tab.kind === "diff" ? diffText : preview?.content ?? "";
  const isCodeEditor =
    tab.kind === "file" &&
    preview?.kind === "text" &&
    (!markdown || markdownMode === "edit");

  return (
    <div className="project-preview-pane">
      <div className="project-preview-toolbar">
        <span className="project-breadcrumb" title={tab.path}>
          {tab.path.split("/").join("  /  ")}
          {tab.kind === "diff" && ` · ${tab.staged ? t("已暂存", "Staged") : t("工作区", "Working tree")}`}
        </span>
        <div className="project-preview-actions">
          {explorerToggle}
          {tab.kind === "file" && markdown && preview?.kind === "text" && (
            <ToggleGroup
              size="sm"
              value={[markdownMode]}
              onValueChange={(value) => {
                if (value[0]) setMarkdownMode(String(value[0]) as "edit" | "preview");
              }}
              aria-label={t("文档模式", "Document mode")}
            >
              <ToggleGroupItem value="edit" aria-label={t("编辑器", "Editor")} title={t("编辑器", "Editor")}>
                <Pencil />
              </ToggleGroupItem>
              <ToggleGroupItem value="preview" aria-label={t("预览", "Preview")} title={t("预览", "Preview")}>
                <Eye />
              </ToggleGroupItem>
            </ToggleGroup>
          )}
          {tab.kind === "diff" && diffContents && !diffContents.binary && (
            <Button
              variant={sideBySide ? "secondary" : "ghost"}
              size="icon-xs"
              aria-pressed={sideBySide}
              aria-label={t("并排对比", "Side-by-side diff")}
              title={t("并排对比", "Side-by-side diff")}
              onClick={() => setSideBySide((value) => !value)}
            >
              <Columns2 />
            </Button>
          )}
          {isCodeEditor && (
            <Button
              variant={minimap ? "secondary" : "ghost"}
              size="icon-xs"
              aria-pressed={minimap}
              aria-label={t("缩略图", "Minimap")}
              title={t("缩略图", "Minimap")}
              onClick={() => setMinimap((value) => !value)}
            >
              <Map />
            </Button>
          )}
          {preview?.kind !== "image" && preview?.kind !== "binary" && (
            <Button
              variant={wrap ? "secondary" : "ghost"}
              size="icon-xs"
              aria-pressed={wrap}
              aria-label={t("自动换行", "Word wrap")}
              title={t("自动换行", "Word wrap")}
              onClick={() => setWrap((value) => !value)}
            >
              <WrapText />
            </Button>
          )}
          <Button
            variant="ghost"
            size="icon-xs"
            disabled={loading || dirty || saving}
            aria-label={t("重新读取文件", "Reload file")}
            title={dirty ? t("请先保存修改", "Save changes first") : t("重新读取文件", "Reload file")}
            onClick={() => setReload((value) => value + 1)}
          >
            <RefreshCw />
          </Button>
          <Button
            variant="ghost"
            size="icon-xs"
            disabled={loading || preview?.kind === "binary" || preview?.kind === "image"}
            aria-label={t("复制内容", "Copy contents")}
            title={t("复制内容", "Copy contents")}
            onClick={() =>
              void window.prospero
                .writeClipboard(tab.kind === "file" ? draft : content)
                .then(() => setNotice(t("已复制", "Copied")))
                .catch((reason) => setError(reportError(reason)))
            }
          >
            <Copy />
          </Button>
          {tab.kind === "file" && preview?.kind === "text" && !preview.truncated && (
            <Button size="xs" disabled={!dirty || saving} onClick={() => void save()}>
              {saving ? <Spinner data-icon="inline-start" /> : <Save data-icon="inline-start" />}
              {t("保存", "Save")}
            </Button>
          )}
        </div>
      </div>

      {diskChanged && (
        <Alert className="m-2 w-auto">
          <AlertDescription className="flex items-center justify-between gap-3">
            <span>{t("文件已在磁盘更新，当前有未保存修改。", "File changed on disk while you have unsaved edits.")}</span>
            <span className="flex items-center gap-1.5">
              <Button size="xs" variant="outline" onClick={forceReload}>
                {t("重新加载", "Reload")}
              </Button>
              <Button size="xs" variant="ghost" onClick={() => setDiskChanged(false)}>
                {t("保留修改", "Keep mine")}
              </Button>
            </span>
          </AlertDescription>
        </Alert>
      )}

      {error && (
        <Alert variant="destructive" className="m-3 w-auto">
          <AlertDescription>{error}</AlertDescription>
        </Alert>
      )}
      {preview?.truncated && (
        <p className="project-tree-message">
          {t("大文件只读预览：仅显示前 1 MB。", "Large file preview: read-only, showing the first 1 MB.")}
        </p>
      )}

      {loading ? (
        <div className="project-preview-loading" role="status">
          <Spinner />
          {t("正在打开文件…", "Opening file…")}
        </div>
      ) : preview?.kind === "image" ? (
        <div className="project-image-preview">
          <img
            src={preview.content}
            alt={tab.path}
            onError={() => setError(t("图片无法解码", "Unable to decode this image"))}
          />
        </div>
      ) : preview?.kind === "binary" ? (
        <Empty>
          <EmptyHeader>
            <EmptyMedia variant="icon">
              <FileQuestion />
            </EmptyMedia>
            <EmptyTitle>{t("二进制文件", "Binary file")}</EmptyTitle>
            <EmptyDescription>{t("此文件不支持文本预览。", "Text preview is not available for this file.")}</EmptyDescription>
          </EmptyHeader>
        </Empty>
      ) : tab.kind === "diff" ? (
        diffContents && !diffContents.binary ? (
          <Suspense
            fallback={
              <div className="project-preview-loading" role="status">
                <Spinner />
                {t("正在加载差异视图…", "Loading diff editor…")}
              </div>
            }
          >
            <MonacoDiffView
              path={tab.path}
              original={diffContents.original}
              modified={diffContents.modified}
              sideBySide={sideBySide}
              wordWrap={wrap}
            />
          </Suspense>
        ) : (
          <UnifiedFallbackView value={diffText} line={active ? tab.line : 0} />
        )
      ) : !error || preview ? (
        markdown && markdownMode === "preview" ? (
          <div className="project-markdown-preview">
            <MarkdownContent value={draft} onError={setError} />
          </div>
        ) : (
          <Suspense
            fallback={
              <div className="project-preview-loading" role="status">
                <Spinner />
                {t("正在加载编辑器…", "Loading editor…")}
              </div>
            }
          >
            <MonacoCodeEditor
              path={tab.path}
              value={draft}
              line={active ? tab.line : 0}
              readOnly={Boolean(preview?.truncated) || saving}
              wordWrap={wrap}
              minimap={minimap}
              onChange={(next) => {
                setDraft(next);
                setNotice("");
              }}
              onSave={() => void save()}
              onCursorChange={setCursor}
            />
          </Suspense>
        )
      ) : null}

      <footer className="project-preview-status">
        <span>
          {notice || (dirty ? t("尚未保存", "Unsaved changes") : tab.kind === "diff" ? "Diff" : monacoLanguage(tab.path))}
        </span>
        <span>
          {tab.kind === "file" && preview?.kind === "text"
            ? `${t("行", "Ln")} ${cursor.line}, ${t("列", "Col")} ${cursor.column} · `
            : ""}
          {preview ? formatSize(preview.size) : ""}
          {preview?.kind === "text" && " · UTF-8"}
        </span>
      </footer>
    </div>
  );
}
