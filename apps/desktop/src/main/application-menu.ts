import { app, Menu, type MenuItemConstructorOptions } from "electron";
import type { AppMenuAction } from "../shared/window-menu";

/**
 * macOS routes key equivalents through the menu bar no matter which view has
 * focus. The native terminal is an NSView outside Chromium and the renderer
 * ignores its shortcuts inside text fields, so commands have to live here to
 * work from both. The renderer still sees keys first in web content and calls
 * preventDefault when it handles one, which keeps each press to one action.
 */
export function installApplicationMenu(language: "zh" | "en", send: (action: AppMenuAction) => void): void {
  if (process.platform !== "darwin") { Menu.setApplicationMenu(null); return; }
  const t = (zh: string, en: string): string => language === "zh" ? zh : en;
  const item = (id: AppMenuAction, label: string, accelerator: string, extra: MenuItemConstructorOptions = {}): MenuItemConstructorOptions =>
    ({ id, label, accelerator, click: () => send(id), ...extra });
  const separator: MenuItemConstructorOptions = { type: "separator" };
  const tabs = Array.from({ length: 9 }, (_, index) => {
    const number = index + 1;
    return item(`tab-${number}` as AppMenuAction, number === 9 ? t("最后一个标签", "Last Tab") : t(`标签 ${number}`, `Tab ${number}`), `Command+${number}`);
  });
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    {
      label: app.name,
      submenu: [
        { role: "about" }, separator,
        item("settings", t("设置…", "Settings…"), "Command+,"), separator,
        { role: "services" }, separator,
        { role: "hide" }, { role: "hideOthers" }, { role: "unhide" }, separator,
        { role: "quit" },
      ],
    },
    {
      label: t("文件", "File"),
      submenu: [
        item("new-session", t("新建会话", "New Session"), "Command+N"),
        item("quick-open", t("快速打开…", "Quick Open…"), "Command+P"),
        separator,
        item("close-tab", t("关闭标签", "Close Tab"), "Command+W"),
        { role: "close", label: t("关闭窗口", "Close Window"), accelerator: "Shift+Command+W" },
      ],
    },
    {
      role: "editMenu",
      submenu: [
        { role: "undo" }, { role: "redo" }, separator,
        { role: "cut" },
        { role: "copy", registerAccelerator: false },
        { role: "paste" },
        { role: "pasteAndMatchStyle" },
        { role: "delete" },
        { role: "selectAll", registerAccelerator: false },
        separator,
        item("project-search", t("在项目中搜索", "Find in Project"), "Shift+Command+F"),
      ],
    },
    {
      role: "viewMenu",
      submenu: [
        item("command", t("命令面板…", "Command Palette…"), "Command+K"),
        item("toggle-sidebar", t("切换侧边栏", "Toggle Sidebar"), "Command+B"),
        item("toggle-focus", t("专注模式", "Focus Mode"), "Alt+Command+F"),
        item("browser", t("内置浏览器", "Built-in Browser"), "Shift+Command+B"),
        separator,
        ...(app.isPackaged ? [] : [{ role: "reload" as const }, { role: "toggleDevTools" as const }, separator]),
        { role: "resetZoom" }, { role: "zoomIn" }, { role: "zoomOut" },
        separator, { role: "togglefullscreen" },
      ],
    },
    {
      label: t("前往", "Go"),
      submenu: [
        item("back", t("后退", "Back"), "Command+["),
        item("forward", t("前进", "Forward"), "Command+]"),
        separator,
        item("previous-tab", t("上一个标签", "Previous Tab"), "Shift+Command+["),
        item("next-tab", t("下一个标签", "Next Tab"), "Shift+Command+]"),
        { label: "", accelerator: "Control+Shift+Tab", visible: false, click: () => send("previous-tab") },
        { label: "", accelerator: "Control+Tab", visible: false, click: () => send("next-tab") },
        separator,
        ...tabs,
      ],
    },
    { role: "windowMenu" },
  ]));
}
