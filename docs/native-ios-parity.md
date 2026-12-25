# Native iOS app: what the React Native app does

The checklist for the SwiftUI rewrite in `apps/ios`. It was taken from a static
read of `apps/mobile` (Expo / React Native 0.86) on 2026-12-25; nothing was run.
Paths are relative to `apps/mobile/`. `[ ]` is not built, `[x]` built and seen
working, `[-]` dropped on purpose (say why).

Facts that shape the work:

- The text of the app is Simplified Chinese, written into the code. There is no
  translation layer.
- No push and no local notifications: every alert is inside the app.
- Most features depend on what the daemon says it can do (section 14). Each has
  a hidden state or an "upgrade the computer" state.
- On iOS the terminal is xterm.js in a web view (`assets/term.html`); Ghostty is
  Android only.
- `README.md` describes features that are not in the code (section 16). Ask
  before building any of them.

## 1. Shell and navigation

- [ ] Routes: home, pair (`mode=scan|manual`, `d=`), settings, host, host edit,
      accounts, orchestration (`runId`), terminals (`cwd`), bots, session,
      files, preview (`path`, `line`, `column`), git
- [ ] Deep links, scheme `prospero`: `pair?d=…`, `host/<id>` with
      `create=shell&cmd=…`, `quickCreate=conversation|directory`, `cwd`,
      `authMode`, `accountId`; every route by its path
- [ ] Theme follows the system or the setting; status bar with it
- [ ] Sheets: bottom, at most 82% high, floating and at most 540 wide from 600
      points; navigation from a sheet waits until it is gone
- [ ] Swipe actions on rows; destructive ones ask first
- [ ] Text prompt with validation and its own error
- [ ] Toast, about 1.4 s, the latest only
- [ ] Split panes from 600 × 420 points: ratio 0.38, start pane 256–380,
      draggable, double tap resets, one saved ratio; for home, session, files,
      git, orchestration and the new-session form
- [ ] iPad: all orientations, not full screen only; widest content 880 (chat),
      860 (terminals), 720 (settings)
- [ ] Liquid Glass on the mode switch, tab bar and pairing; Reduce Transparency

## 2. Home

- [ ] Mode switch 助理 / 编码, saved; unread dot on 助理
- [ ] Host pill: green connected, amber slow (≥ 300 ms) or connecting, red
      failed, grey idle; opens the list of computers
- [ ] 更多: 远程终端 (count of running), 账号与模型源, 任务编排, 应用设置
- [ ] No computers yet: 扫码配对, 手动输入配对码, 使用命令行配对
- [ ] Connecting, failed (with the error), idle; 重新连接; pull to reconnect
- [ ] On appearing: reload hosts, restore the last one, connect to all of them
- [ ] Bottom bar in 编码: 会话, 终端 (dot when any runs), 编排, 新建
- [ ] Search over title, preview, agent, status and path
- [ ] Filters: 全部 / 运行中 N / 已归档 N (split: plus the current workspace)
- [ ] 待处理: sessions that wait for approval (amber) or input (blue)
- [ ] 置顶会话; 最近 (count from settings, without those in 待处理)
- [ ] Workspace tree: alias, short path, pin, activity, count, +; swipe 新会话,
      置顶, 编辑, 移除; 任务工作区 for Goal worktrees; empty state
- [ ] Session row: agent, title, 对话/TUI, subtitle, status; swipe 置顶;
      order: needs attention, running, pinned, recent
- [ ] 已配对电脑: select, edit, delete (says credentials go), 添加设备
- [ ] Workspace menu: 添加工作区, 已归档会话, sort 最近使用 / 名称, expand all
- [ ] Rename a workspace locally (≤ 60 characters; empty restores)
- [ ] Add a workspace: picker when connected, typed path otherwise

## 3. Assistant (Bots)

- [ ] States: connecting, not supported by the computer, loading, error
- [ ] List: search, 新建助理, assistants first, 最近对话, unread (99+),
      等你确认 / 正在回复…
- [ ] Chat: top bar (profile, thread name, 历史对话), notice banner 知道了,
      已记住：… with 撤销 for ten minutes, interrupt
- [ ] A missing main thread is made when the chat opens, never by the list
- [ ] Feishu threads are read only
- [ ] Composer: up to 4 pictures from the library, 8000 characters, voice when
      empty, two starter phrases that fill and do not send; drafts in memory
- [ ] Profile: 提醒 (done, 推迟 one hour), 最近更新 (six, unread first),
      等你回应, 定时安排 (four, switch), 记忆 (three), 历史对话, 设置
- [ ] Tasks: list, three one-tap templates, run now, edit, pause, delete;
      editor with type, presets, delivery, red dot, Feishu chat
- [ ] Memory: search, six categories, add, edit, pin, remove, 最近移除;
      Markdown documents by scope with unsaved warning
- [ ] Threads: new, select, unread, delete
- [ ] Settings: harness (Codex, Claude Code, Antigravity, DeepSeek, Pi,
      OpenCode; switching starts a new main thread), API source, model and
      effort, capabilities, Feishu status and reconnect, sub Bots, role and
      avatar presets, system prompt

## 4. Pairing

- [ ] Scan a QR code; camera refused: ask again or open Settings
- [ ] Hint of computers found on the network (8 s, information only)
- [ ] Paste a code; type `IP[:port]` and a code
- [ ] `prospero://pair?d=…` pairs without asking for the camera
- [ ] Success opens the computer; three kinds of failure are told apart
- [ ] Pairing again updates the record; a direct-only code never replaces a
      relay-only host

## 5. Computer and new session

- [ ] Header, status, banner; chips 当前 / 归档 / per agent
- [ ] Summary card: status, latency, path, memory, three quota pills; details
      (system, load, uptime, daemon, path, quota windows, tokens, cost), every
      60 s
- [ ] Goal panel with gates answered in place
- [ ] Project groups, collapsed state saved; swipe 新会话
- [ ] Session rows: pending count, 离线前, nested subagents and workers; swipe
      归档 / 继续 / 历史, 文件, 删除
- [ ] Archive in pages
- [ ] New session: workspace, agent (claude, codex, agy, pi, deepseek,
      opencode, grok, trae, shell), 订阅登录态 or API 模型源, model, effort
- [ ] Advanced: 对话 / 终端, DeepSeek preset, 对话 / Goal, approval policy
      (YOLO asks), 执行 / Plan, 接回本机对话
- [ ] Codex conflict when the computer holds the conversation
- [ ] Progress while creating: time, long-wait text from 12 s, 停止等待 (does
      not cancel on the computer)
- [ ] Workspace picker: home, up, folders, new folder, errors, empty
- [ ] 停止并归档 / 继续对话; bind a native conversation to an agent terminal
- [ ] Connection settings: 自动 / 直连 / 中继, addresses, relay address,
      重新扫码配对 when the relay credentials are gone

## 6. Session

- [ ] Top bar: title, status, time, account, pending, the tightest quota from
      80%; title switches session on a phone
- [ ] Wide: a rail with the workspace tree
- [ ] Loading states told apart: connecting, cannot connect, not fetched yet
- [ ] Menu: pin, search, text size, 性能读数, 创建会话分支, Goal 任务图,
      模型与 Plan 模式, 用量与限流, 审批策略, files, changes, workspace
      terminal, stop and archive / continue, end
- [ ] Agent settings: mode, model, effort, 压缩当前上下文
- [ ] Composer: return is a new line, expand, toolbar (@, /, $, heading, code,
      attach, voice), + sheet, meta pills, stop when busy
- [ ] Quick replies send at once; different when idle and when busy
- [ ] `/skills`, `/compact`, `/model`, `/plan` handled by the app
- [ ] @ file and $ skill completion (120 ms, at most 8)
- [ ] 待发送: up to four shown, 改为引导, remove
- [ ] Pictures: up to 6, JPEG, long edge ≤ 1568, ≤ 6 MB; camera and library
- [ ] Archived: read only, tap to continue
- [ ] Subagents: chips, each its own conversation

## 7. Conversation

- [ ] Follows the end; 查看新内容 ↓; keyboard goes away by dragging
- [ ] Working indicator with 停止; 发送中…
- [ ] User messages selectable; pictures with retry
- [ ] Assistant: Markdown, 思考过程, finish reason, tokens, cost, 复制全文,
      选择复制
- [ ] Codex: 执行过程 / 正在执行 · N 项, 文件产出; others 已完成 N 项操作
- [ ] Tool cards: expand, long press copies, full output on demand, diff
- [ ] 本轮改动: per file, open, diff
- [ ] Permission: 拒绝 / 允许一次 / 始终允许此类操作; quiet when automatic
- [ ] Question: one or many, descriptions, free text, secret input
- [ ] Subagent card, trajectory card, error with 重发上一条
- [ ] Search across everything
- [ ] Markdown: headings, lists, quotes, rules, code, tables, pictures, bold,
      italic, code, links; unfinished code blocks while streaming; only links
      to project files open
- [ ] Pictures: web, data (≤ 8 MB), project files (≤ 6 MB)
- [ ] Mathematics: `$…$`, `\(…\)`, `$$…$$`, `\[…\]`; `$5 and $10` is not
- [ ] Code: language, 复制, colours, bracket pairs; plain above 80 000
      characters
- [ ] Diff: one column, both line numbers, first 14 lines then the rest

## 8. Terminal

- [ ] List: new shell (home, ten workspaces, browse, path), running and ended,
      open, close, restart, delete; errors for no permission and no service
- [ ] View: 3000 lines back, light and dark, restored from a snapshot
- [ ] Touch: tap focuses (or clicks in mouse mode), scroll with inertia and
      without opening the keyboard, pinch for size
- [ ] OSC 52 writes the clipboard; reading it is refused
- [ ] Hardware keyboard: copy, paste, Command and Option editing
- [ ] Offline: input frozen under 重试连接; nothing queued or replayed
- [ ] Ended: select, copy all, find, restart, delete
- [ ] Paste in pieces of 8192 bytes; a partial paste is said
- [ ] Key bar: input row (Esc, history of 30, 填入, 发送 ⏎), main row (Ctrl,
      Esc, Tab, 换行, ⇧Tab, arrows, space, Enter, ^O, 粘贴, 选词/链接),
      more (Opt, ⌫, Del, Home, End, PgUp, PgDn, `/ - ~ |`, ^C…^K, 88列宽屏,
      复制全部, 查找, A−, A+, 跟随系统, keyboard, bottom)
- [ ] Held keys repeat (260 ms, then 68 ms); Ctrl and Opt are one-shot
- [ ] Full screen; find with ↑ ↓ ×; 选词/链接 sheet with six links
- [ ] Performance readings: path, round trip, echo, frames, KB/s
- [ ] Sizes 8–20; follows Dynamic Type unless set

## 9. Files, preview, Git

- [ ] Browse, up, refresh, 新建夹, 上传 (256 KB pieces)
- [ ] Swipe 下载 (share), 重命名, 删除 (empty folders only)
- [ ] Editor with 保存 and unsaved warnings; over 1 MB read only; binary said
- [ ] 预览 / 源码 / 编辑 over one draft; bracket colours
- [ ] Preview: path, size, the line referred to, copy, pictures, first 1 MB
- [ ] Git: branch, ahead and behind, staged first, swipe 暂存 / 取消暂存 /
      丢弃, diff, commit when something is staged; not a repository, clean
- [-] Push, pull, branches, log: the React Native app has none either

## 10. Settings

- [ ] 设备管理
- [ ] 主题模式: 跟随系统 / 浅色 / 深色
- [ ] 对话字体大小 12–22 (15), with a preview
- [ ] 首页近期对话数量 3 / 5 / 8 / 10 (5)
- [ ] 快捷指令: two lists, ≤ 24 lines of ≤ 500 characters, defaults
- [-] 设备切换震动: nothing reads it
- [-] `backgroundProgressEnabled`, `overlayProgressEnabled`,
      `sessionActionsHidden`: stored, never used

## 11. Accounts and model sources

- [ ] 订阅管理: filters, new login environment, status, plan, quota, 登录
      (opens a terminal), token and credentials for Claude, default, rename,
      sign out, delete
- [ ] Old API profiles: editor, 测试 API 连接, 验证 Agent 执行, key
- [ ] API 模型源: create, enable, keys, models (search, add, enable, default),
      read the provider's list, tidy old profiles
- [ ] Keys go to the computer and are never shown again

## 12. Orchestration

- [ ] Runs, active and ended; every 5 s; read only without permission
- [ ] Run: progress, counts, gates, 自动运行 / 暂停 / 继续, 完成, 放弃, 删除
- [ ] Tasks as 拓扑 or 列表: 派发, 停止, 取消, 重试, open the worker, details
- [ ] Graph editor: goal, nodes, dependencies, undo and redo (80), validation
- [ ] Automation and worker forms
- [ ] Templates kept on the phone
- [ ] Worktrees: 检查, 摘要, files, 清理; those left by deleted runs

## 13. Voice, connection, storage

- [ ] Hold to speak (180 ms), slide up 64 points to cancel; never sends
- [ ] iOS 26+: Chinese and English together, on the device; older: Chinese
- [ ] Auto mode races direct (6 s) and relay (15 s); back-off 400 ms to 8 s
- [ ] Ping every 15 s, reconnect after 35 s of silence; reconnect on return
- [ ] Queue of 50 while offline, in memory: sends, replies to permissions,
      interrupts, gates, policy, end. Never terminal input or new sessions
- [ ] Every diagnosis has its own words (setup, relay, reachability)
- [ ] Kept on the phone: pairing token, relay ticket and device keys in the
      Keychain; hosts, mode, last host, settings, workspaces, pins, recent
      sessions (200), drafts (7 days), sizes, templates
- [ ] Existing pairings carry over: same bundle identifier and Keychain items;
      without the device key every computer must be paired again

## 14. What the daemon must say it can do

Sessions: lifecycle, fork, remote terminal, terminal tail attach, model at
creation, workspace roots, workspace summary, subagent history, attachment
previews. Accounts: agent accounts, API profiles, protocols, validation, model
sources. Orchestration: snapshot, manual, graph, automation, management,
lifecycle, worktrees, `executions.query.v1`, `operations.query.v1`. Others:
`bots.v1`, DeepSeek harness and trajectory. (`src/lib/connection.ts:217-326`)

## 15. Haptics

Selection for keys and dividers; light for send and paste; medium for swipes,
interrupt and starting to speak; success for copy, save, upload, delete and
commit; warning before anything destructive.

## 16. In the README only

Edge mode and the multi-device home, notification settings and the floating
progress window, settings sub-pages, sorting of devices and directories, the
device carousel, long press on the capsule, the toolbar collapse button, ntfy.
