import { useEffect, useMemo, useState } from "react";
import { FileCode2, Search } from "lucide-react";
import { Dialog, DialogContent, DialogDescription, DialogHeader, DialogTitle } from "../components/ui/dialog";
import { Input } from "../components/ui/input";
import { Spinner } from "../components/ui/spinner";
import { useLocale } from "../locale";
import { cn } from "../lib/utils";
import { reportError } from "../state";
import { fileName, parentPath } from "./tool-state";

export function QuickOpenDialog({
  root,
  open,
  onOpenChange,
  onSelect,
}: {
  root: string;
  open: boolean;
  onOpenChange: (open: boolean) => void;
  onSelect: (path: string) => void;
}) {
  const { t } = useLocale();
  const [files, setFiles] = useState<string[]>([]);
  const [query, setQuery] = useState("");
  const [activeIndex, setActiveIndex] = useState(0);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string>();

  useEffect(() => {
    if (!open || !root) return;
    let mounted = true;
    setLoading(true);
    setError(undefined);
    setQuery("");
    setActiveIndex(0);
    void window.prospero
      .listProjectAllFiles(root)
      .then((items) => {
        if (mounted) setFiles(items);
      })
      .catch((reason) => {
        if (mounted) setError(reportError(reason));
      })
      .finally(() => {
        if (mounted) setLoading(false);
      });
    return () => {
      mounted = false;
    };
  }, [open, root]);

  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return files.slice(0, 80);
    const tokens = q.split(/\s+/).filter(Boolean);
    const matches: Array<{ path: string; score: number }> = [];
    for (const item of files) {
      const lower = item.toLowerCase();
      if (!tokens.every((token) => lower.includes(token))) continue;
      const base = fileName(item).toLowerCase();
      const score = base.startsWith(q) ? 0 : base.includes(q) ? 1 : 2;
      matches.push({ path: item, score });
    }
    matches.sort((a, b) => a.score - b.score || a.path.localeCompare(b.path));
    return matches.slice(0, 80).map((item) => item.path);
  }, [files, query]);

  useEffect(() => {
    setActiveIndex(0);
  }, [query]);

  const choose = (path: string): void => {
    onOpenChange(false);
    onSelect(path);
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="quick-open-dialog">
        <DialogHeader className="sr-only">
          <DialogTitle>{t("快速打开文件", "Quick Open File")}</DialogTitle>
          <DialogDescription>{t("输入文件名或路径快速跳转到代码", "Search files by name or path")}</DialogDescription>
        </DialogHeader>
        <div className="quick-open-search">
          <Search />
          <Input
            autoFocus
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            placeholder={t("输入文件名或路径跳转到文件…", "Type a filename or path to open…")}
            aria-label={t("搜索项目文件", "Search project files")}
            onKeyDown={(event) => {
              if (event.key === "ArrowDown") {
                event.preventDefault();
                setActiveIndex((current) => Math.min(Math.max(0, filtered.length - 1), current + 1));
              } else if (event.key === "ArrowUp") {
                event.preventDefault();
                setActiveIndex((current) => Math.max(0, current - 1));
              } else if (event.key === "Enter" && filtered[activeIndex]) {
                event.preventDefault();
                choose(filtered[activeIndex]);
              }
            }}
          />
        </div>
        <div className="quick-open-results" role="listbox" aria-label={t("匹配文件", "Matching files")}>
          {loading ? (
            <div className="quick-open-empty" role="status">
              <Spinner />
              <span>{t("正在索引项目文件…", "Indexing project files…")}</span>
            </div>
          ) : error ? (
            <div className="quick-open-empty" role="alert">
              {error}
            </div>
          ) : filtered.length === 0 ? (
            <div className="quick-open-empty">{t("没有匹配的文件", "No matching files")}</div>
          ) : (
            filtered.map((item, index) => (
              <button
                key={item}
                type="button"
                role="option"
                aria-selected={index === activeIndex}
                className={cn("quick-open-item", index === activeIndex && "is-selected")}
                onMouseEnter={() => setActiveIndex(index)}
                onClick={() => choose(item)}
              >
                <FileCode2 />
                <span className="quick-open-name">{fileName(item)}</span>
                <span className="quick-open-dir">{parentPath(item)}</span>
              </button>
            ))
          )}
        </div>
      </DialogContent>
    </Dialog>
  );
}
