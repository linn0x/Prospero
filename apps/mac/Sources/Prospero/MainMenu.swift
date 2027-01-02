import AppKit

@MainActor
enum MainMenu {
  static func install() {
    let main = NSMenu()
    func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
      let menu = NSMenu(title: title)
      items.forEach(menu.addItem)
      let item = NSMenuItem()
      item.submenu = menu
      main.addItem(item)
      return menu
    }
    func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, tag: Int = 0) -> NSMenuItem {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = mods
      item.tag = tag
      return item
    }
    typealias W = WindowController
    let services = item(L("Services", "服务"), nil)
    services.submenu = NSMenu()
    NSApp.servicesMenu = services.submenu
    _ = menu("Prospero", [
      item(L("About Prospero", "关于 Prospero"), #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
      item(L("Settings…", "设置…"), #selector(W.showSettings(_:)), ","), .separator(),
      services, .separator(),
      item(L("Hide Prospero", "隐藏 Prospero"), #selector(NSApplication.hide(_:)), "h"),
      item(L("Hide Others", "隐藏其他"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
      item(L("Show All", "全部显示"), #selector(NSApplication.unhideAllApplications(_:))), .separator(),
      item(L("Quit Prospero", "退出 Prospero"), #selector(NSApplication.terminate(_:)), "q"),
    ])
    _ = menu(L("File", "文件"), [
      item(L("New Terminal", "新建终端"), #selector(W.newTerminal(_:)), "t"),
      item(L("New Session", "新建会话"), #selector(W.newSession(_:)), "n"),
      item(L("New Swarm…", "新建 Swarm…"), #selector(W.newSwarm(_:))),
      item(L("New Bot…", "新建 Bot…"), #selector(W.newBot(_:))),
      item(L("New Browser Page", "新建网页"), #selector(W.newBrowser(_:)), "b", [.command, .shift]),
      item(L("New Window", "新建窗口"), #selector(AppDelegate.newWindow(_:)), "n", [.command, .shift]), .separator(),
      item(L("Open File Quickly…", "快速打开文件…"), #selector(W.quickOpen(_:)), "p"),
      item(L("Open Session or Project…", "打开会话或项目…"), #selector(W.openSession(_:)), "p", [.command, .shift]),
      item(L("Command Palette…", "命令面板…"), #selector(W.commandPalette(_:)), "k"), .separator(),
      item(L("Archived Sessions…", "已归档的会话…"), #selector(W.showArchived(_:))),
      item(L("Rename Session…", "重命名会话…"), #selector(W.renameSession(_:)), "r", [.command, .option]),
      item(L("Pin or Unpin Session", "置顶或取消置顶会话"), #selector(W.pinSession(_:)), "p", [.command, .option]),
      item(L("Archive Session", "归档会话"), #selector(W.archiveSession(_:)), "a", [.command, .shift]), .separator(),
      item(L("Save File", "保存文件"), #selector(W.saveFile(_:)), "s"),
      item(L("Close", "关闭"), #selector(W.closePane(_:)), "w"),
      item(L("Close Window", "关闭窗口"), #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
    ])
    _ = menu(L("Edit", "编辑"), [
      item(L("Undo", "撤销"), Selector(("undo:")), "z"), item(L("Redo", "重做"), Selector(("redo:")), "z", [.command, .shift]), .separator(),
      item(L("Cut", "剪切"), #selector(NSText.cut(_:)), "x"), item(L("Copy", "拷贝"), #selector(NSText.copy(_:)), "c"),
      item(L("Paste", "粘贴"), #selector(NSText.paste(_:)), "v"), item(L("Select All", "全选"), #selector(NSText.selectAll(_:)), "a"), .separator(),
      item(L("Find…", "查找…"), #selector(W.find(_:)), "f"), item(L("Find Next", "查找下一个"), #selector(W.findNext(_:)), "g"),
      item(L("Find Previous", "查找上一个"), #selector(W.findPrevious(_:)), "g", [.command, .shift]), .separator(),
      item(L("Search in Project", "搜索项目内容"), #selector(W.searchProject(_:)), "f", [.command, .shift]),
      item(L("Search Sessions", "搜索会话"), #selector(W.searchSessions(_:))),
    ])
    let arrows = [NSLeftArrowFunctionKey, NSRightArrowFunctionKey, NSUpArrowFunctionKey, NSDownArrowFunctionKey].map { String(UnicodeScalar($0)!) }
    let edges = [L("Focus Left Pane", "切到左侧分屏"), L("Focus Right Pane", "切到右侧分屏"), L("Focus Upper Pane", "切到上方分屏"), L("Focus Lower Pane", "切到下方分屏")]
    _ = menu(L("View", "显示"), [
      item(L("Toggle Sidebar", "显示或隐藏侧栏"), #selector(W.switchSidebar(_:)), "b"),
      item(L("Toggle Tools", "显示或隐藏工具"), #selector(W.toggleTools(_:))),
      item(L("Focus Mode", "专注模式"), #selector(W.toggleFocusMode(_:)), "f", [.command, .option]), .separator(),
      item(L("Split Right", "向右分屏"), #selector(W.splitRight(_:)), "d"),
      item(L("Split Down", "向下分屏"), #selector(W.splitDown(_:)), "d", [.command, .shift]),
      .separator(), item(L("Previous Session", "返回上一个会话"), #selector(W.goBack(_:)), arrows[0], [.command, .control]),
      item(L("Next Session", "前往下一个会话"), #selector(W.goForward(_:)), arrows[1], [.command, .control]),
      item(L("Next Session That Waits", "下一个待处理的会话"), #selector(W.nextWaiting(_:)), "a", [.command, .option]), .separator(),
      item(L("Previous Question", "上一个提问"), #selector(W.stepQuestion(_:)), arrows[2], [.command, .control], tag: -1),
      item(L("Next Question", "下一个提问"), #selector(W.stepQuestion(_:)), arrows[3], [.command, .control], tag: 1), .separator(),
    ] + edges.indices.map { item(edges[$0], #selector(W.focusPane(_:)), arrows[$0], [.command, .option], tag: $0) } + [
      .separator(), item(L("Enter Full Screen", "进入全屏幕"), #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
    ])
    _ = menu(L("Page", "网页"), [
      item(L("Open Location…", "打开网址…"), #selector(W.editAddress(_:)), "l"), item(L("Reload", "重新载入"), #selector(W.reloadPage(_:)), "r"), .separator(),
      item(L("Back", "后退"), #selector(W.pageBack(_:)), "["), item(L("Forward", "前进"), #selector(W.pageForward(_:)), "]"),
    ])
    let alternates = [item("", #selector(W.nextTab(_:)), "\t", .control), item("", #selector(W.previousTab(_:)), "\u{19}", [.control, .shift])]
    for (alternate, title) in zip(alternates, [L("Next Tab", "下一个标签"), L("Previous Tab", "上一个标签")]) {
      alternate.title = title
      alternate.isHidden = true
      alternate.allowsKeyEquivalentWhenHidden = true
    }
    let window = menu(L("Window", "窗口"), [
      item(L("Minimize", "最小化"), #selector(NSWindow.performMiniaturize(_:)), "m"), item(L("Zoom", "缩放"), #selector(NSWindow.performZoom(_:))), .separator(),
      item(L("Previous Tab", "上一个标签"), #selector(W.previousTab(_:)), "[", [.command, .shift]),
      item(L("Next Tab", "下一个标签"), #selector(W.nextTab(_:)), "]", [.command, .shift]),
      item(L("Move Tab Left", "标签左移"), #selector(W.moveTab(_:)), arrows[0], [.command, .control, .shift], tag: -1),
      item(L("Move Tab Right", "标签右移"), #selector(W.moveTab(_:)), arrows[1], [.command, .control, .shift], tag: 1),
    ] + alternates + (0..<9).map { item($0 == 8 ? L("Last Tab", "最后一个标签") : L("Tab \($0 + 1)", "标签 \($0 + 1)"), #selector(W.selectTab(_:)), String($0 + 1), tag: $0) })
    NSApp.windowsMenu = window
    NSApp.mainMenu = main
  }
}
