# Native iOS app: what the React Native app does

The checklist for the SwiftUI rewrite in `apps/ios`. It was taken from a static
read of `apps/mobile` (Expo / React Native 0.86) on 2026-12-25; nothing was run.
Paths are relative to `apps/mobile/`.

The marks were set on 2026-12-25 from reading `apps/ios` (and its data layer in
`apps/mac/Sources/ProsperoKit`), with `apps/ios/Prospero/Terminal/TerminalScreen.swift`
as it was at 07:29:

- `[x]` built and exercised by the UI tests (`apps/ios/UITests/Flows.swift`) in
  the simulator against a real daemon
- `[~]` built (the code exists and compiles), not exercised
- `[ ]` not built; when it is partly there, the words in parentheses say what is
  missing
- `[-]` dropped on purpose, with the reason

Where one line of the React Native list was half done, it is split into two.

> **The marks below are older than the app.** They describe the first native
> build, which redesigned the screens (system tab bar, forms, menus). After
> that the app was laid out again screen by screen from the React Native app,
> with both running side by side in simulators against one test daemon; see
> "State after the restore rounds" at the end, which is the current account.
> Where the two disagree, that section is right.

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

- [x] Routes: home, pair (`mode=scan|manual`, `d=`), settings, host, host edit,
      accounts, orchestration (`runId`), terminals, bots, session,
      files, preview (`path`, `line`), git (host and host edit are one page;
      pair and settings are sheets; the run page and `line` are not exercised)
- [ ] Routes: terminals (`cwd`), preview (`column`) (the terminals tab takes no
      folder; a preview marks a line, not a column)
- [~] Deep links, scheme `prospero`: `pair?d=…`, `host/<id>` with
      `quickCreate=conversation|directory`, `cwd`
- [ ] Deep links: `host/<id>` with `create=shell&cmd=…`, `authMode`,
      `accountId`; every route by its path (`create` only opens the
      new-session sheet, no shell is started and `cmd` is not read; other
      paths are ignored)
- [x] Theme follows the system or the setting; status bar with it (dark seen by
      screenshot, through `--theme`)
- [x] Sheets: bottom, at most 82% high, floating and at most 540 wide from 600
      points; navigation from a sheet waits until it is gone (system sheets
      and detents; the sizes are the system's)
- [~] Swipe actions on rows
- [ ] Swipe actions: destructive ones ask first (closing or deleting a terminal
      in the list and deleting a run template do not ask)
- [~] Text prompt with validation and its own error
- [x] Toast, about 1.4 s, the latest only
- [~] Split panes from 600 × 420 points: ratio 0.38, start pane 256–380,
      draggable, double tap resets, one saved ratio; for home, session, files,
      git, orchestration (seen in an iPad screenshot)
- [ ] Split panes: for the new-session form (it stays a sheet)
- [~] iPad: all orientations, not full screen only; widest content 880 (chat)
- [ ] iPad: widest content 860 (terminals), 720 (settings) (no width limit)
- [~] Liquid Glass on the mode switch, tab bar and pairing; Reduce Transparency
      (system tab bar and `glassEffect`; there is no mode switch any more)

## 2. Home

- [-] Mode switch 助理 / 编码, saved; unread dot on 助理 (replaced by the four
      tabs 助理 / 会话 / 终端 / 编排; the tab is saved and 助理 carries the
      unread count)
- [x] Host pill: green connected, amber slow (≥ 300 ms) or connecting, red
      failed, grey idle; opens the list of computers (opening the list is not
      exercised)
- [x] 更多: 远程终端 (count of running), 账号与模型源, 任务编排, 应用设置
      (远程终端 and 任务编排 are tabs; there is no count of running terminals)
- [~] No computers yet: 扫码配对, 手动输入配对码, 使用命令行配对 (one button;
      manual entry is a tab of the pairing sheet, the command line a line of
      text)
- [~] Connecting, failed (with the error), idle; 重新连接; pull to reconnect
- [x] On appearing: reload hosts, restore the last one, connect to all of them
- [-] Bottom bar in 编码: 会话, 终端 (dot when any runs), 编排, 新建 (replaced
      by the tab bar; 新建 is in the navigation bar; no dot on 终端)
- [~] Search over title, preview, agent, status and path
- [~] Filters: 全部 / 运行中 / 已归档
- [ ] Filters: the counts N; split: plus the current workspace
- [~] 待处理: sessions that wait for approval (amber) or input (blue)
- [~] 置顶会话; 最近 (count from settings, without those in 待处理)
- [~] Workspace tree: alias, short path, pin; 新会话, 置顶, 编辑, 移除 (in a
      menu, not swipes); empty state
- [ ] Workspace tree: activity, count, +; 任务工作区 for Goal worktrees
- [x] Session row: agent, title, 对话/TUI, subtitle, status; swipe 置顶;
      order: needs attention, running, pinned, recent (the swipe is not
      exercised)
- [~] 已配对电脑: select, edit, delete (says credentials go), 添加设备
- [~] Workspace menu: 添加工作区, 已归档会话, sort 最近使用 / 名称
- [ ] Workspace menu: expand all
- [~] Rename a workspace locally (≤ 60 characters; empty restores)
- [~] Add a workspace: picker when connected
- [ ] Add a workspace: typed path otherwise (offline the picker only fails)

## 3. Assistant (Bots)

- [x] States: connecting, not supported by the computer, loading, error (only
      the loaded list was seen)
- [x] List: search, 新建助理, assistants first, 最近对话, unread (99+),
      等你确认 / 正在回复…
- [x] Chat: top bar (profile, thread name, 历史对话), notice banner 知道了,
      已记住：… with 撤销 for ten minutes, interrupt (the banners are not
      exercised)
- [x] A missing main thread is made when the chat opens, never by the list
- [~] Feishu threads are read only
- [~] Composer: pictures from the library, voice when empty; drafts (kept seven
      days, not only in memory)
- [ ] Composer: up to 4 pictures, 8000 characters, two starter phrases that
      fill and do not send (it is the session composer: 6 pictures, 100 000
      characters, and the session quick replies, which send at once)
- [~] Profile: 提醒 (done, 推迟 one hour), 最近更新 (six, unread first),
      等你回应, 定时安排 (four, switch), 记忆 (three), 历史对话, 设置
- [~] Tasks: list, three one-tap templates, run now, edit, pause, delete;
      editor with type, presets, delivery, red dot, Feishu chat
- [~] Memory: search, six categories, add, edit, pin, remove, 最近移除;
      Markdown documents by scope with unsaved warning
- [~] Threads: new, select, unread, delete
- [~] Settings: harness (Codex, Claude Code, Antigravity, DeepSeek, Pi,
      OpenCode; switching starts a new main thread), API source, model and
      effort, capabilities, Feishu status and reconnect, sub Bots, role and
      avatar presets, system prompt

## 4. Pairing

- [~] Scan a QR code; camera refused: ask again or open Settings
- [~] Hint of computers found on the network (8 s, information only)
- [~] Paste a code; type `IP[:port]` and a code (the tests pair by a launch
      argument through the same `AppModel.pair`, not through this form)
- [~] `prospero://pair?d=…` pairs without asking for the camera
- [x] Success opens the computer; three kinds of failure are told apart (the
      failures are not exercised)
- [~] Pairing again updates the record; a direct-only code never replaces a
      relay-only host

## 5. Computer and new session

- [-] Header, status, banner; chips 当前 / 归档 / per agent (the host screen's
      session list is merged into the 会话 tab, whose filter replaces the
      chips; there is no filter per agent)
- [x] Summary card: status, latency, path, memory; details (system, load,
      uptime, daemon, path)
- [ ] Summary card: three quota pills; details: quota windows, tokens, cost;
      every 60 s (the page shows what the computer said when it connected and
      never asks again)
- [ ] Goal panel with gates answered in place
- [~] Project groups, collapsed state saved; swipe 新会话 (in the 会话 tab;
      新会话 is in the group's menu)
- [~] Session rows: pending count; swipe 归档 / 继续
- [ ] Session rows: 离线前, nested subagents and workers; swipe 历史, 文件,
      删除
- [~] Archive in pages
- [x] New session: workspace, agent (claude, codex, agy, pi, deepseek,
      opencode, grok, trae, shell), 订阅登录态 or API 模型源, model, effort
      (a Claude session with the defaults was made)
- [~] Advanced: 对话 / 终端, DeepSeek preset, 对话 / Goal, approval policy
      (YOLO asks), 执行 / Plan, 接回本机对话
- [~] Codex conflict when the computer holds the conversation
- [~] Progress while creating: time, long-wait text from 12 s, 停止等待 (does
      not cancel on the computer)
- [x] Workspace picker: home, up, folders, new folder, errors, empty (folders
      were walked and one chosen)
- [~] 停止并归档 / 继续对话
- [ ] Bind a native conversation to an agent terminal (`Computer` can ask for
      the candidates and resume with one; no screen does)
- [x] Connection settings: 自动 / 直连 / 中继 (seen, not changed)
- [ ] Connection settings: addresses, relay address, 重新扫码配对 when the
      relay credentials are gone (addresses are listed and cannot be added,
      removed or given a port; the relay address is not shown; 仅中继 is only
      hidden when there is no relay)

## 6. Session

- [x] Top bar: title
- [ ] Top bar: status, time, account, pending, the tightest quota from
      80%; title switches session on a phone (status and account are only the
      heading of the menu)
- [~] Wide: a rail with the workspace tree (the 会话 list stays beside the
      session)
- [~] Loading states told apart: connecting, cannot connect, not fetched yet
- [x] Menu: pin, search, text size, 创建会话分支,
      模型与 Plan 模式, 用量与限流, 审批策略, files, changes, workspace
      terminal, stop and archive / continue, end (opened; files and changes
      were used)
- [-] Menu: 性能读数 (diagnostics only; the UI is kept minimal)
- [ ] Menu: Goal 任务图
- [~] Agent settings: mode, model, effort, 压缩当前上下文
- [~] Composer: return is a new line, attach, voice, + sheet, stop when busy
- [ ] Composer: expand, toolbar (@, /, heading, code), meta pills (the field
      grows to eight lines; @ is 引用文件 under +)
- [-] Composer: toolbar `$` (the daemon does not support skill completion)
- [~] Quick replies send at once; different when idle and when busy
- [~] `/compact`, `/model`, `/plan` handled by the app
- [ ] `/skills` handled by the app (it is sent to the agent as text)
- [ ] @ file completion (120 ms, at most 8) (no completion while typing; a
      file is picked from a sheet under +)
- [-] $ skill completion (the daemon does not support it)
- [~] 待发送: up to four shown, 改为引导, remove
- [~] Pictures: up to 6, JPEG, long edge ≤ 1568, ≤ 6 MB; camera and library
- [~] Archived: read only, tap to continue
- [~] Subagents: each its own conversation (opened from its card)
- [ ] Subagents: chips

## 7. Conversation

- [~] Follows the end; 查看新内容 ↓; keyboard goes away by dragging
- [~] Working indicator with 停止
- [ ] 发送中… (a message shows only when the computer sends it back; nothing
      marks one that is on its way or waits for the connection)
- [~] User messages selectable; pictures with retry
- [x] Assistant: Markdown, 思考过程, finish reason, tokens, cost, 复制全文,
      选择复制 (the Markdown was exercised)
- [~] Codex: 正在执行 · N 项, one folded line for each turn; others
      已完成 N 项操作
- [ ] Codex: 执行过程, 文件产出 (a finished turn reads 已完成 N 项操作 as for
      the others; there is no list of the files it produced)
- [~] Tool cards: expand, long press copies, full output on demand, diff
- [~] 本轮改动: per file, open, diff
- [x] Permission: 拒绝 / 允许一次 / 始终允许此类操作; quiet when automatic
      (允许一次 was answered)
- [x] Question: one or many, descriptions, free text, secret input (a card was
      shown, not answered)
- [~] Subagent card, trajectory card, error with 重发上一条
- [~] Search across everything
- [x] Markdown: headings, lists, quotes, rules, code, tables, pictures, bold,
      italic, code, links; unfinished code blocks while streaming; only links
      to project files open
- [~] Pictures: web, data (≤ 8 MB), project files (≤ 6 MB)
- [~] Mathematics: `$…$`, `\(…\)`, `$$…$$`, `\[…\]`; `$5 and $10` is not
- [x] Code: language, 复制, colours; plain above 80 000
      characters
- [ ] Code: bracket pairs
- [~] Diff: one column, both line numbers, first 14 lines then the rest

## 8. Terminal

The terminal is native SwiftTerm, not a web view. What SwiftTerm does by itself
was not read; it is said where a mark rests on it.

- [x] List: new shell (home), running, open
- [~] List: new shell (ten workspaces, browse), ended, close, restart, delete;
      error for no permission
- [ ] List: new shell (path); error for no service (no typed path;
      `terminal.remote.v1` is never asked about)
- [~] View: light and dark, restored from a snapshot
- [ ] View: 3000 lines back (the scrollback is left at SwiftTerm's own)
- [~] Touch: tap focuses (or clicks in mouse mode), scroll with inertia and
      without opening the keyboard, pinch for size (all but the pinch is
      SwiftTerm's)
- [~] OSC 52 writes the clipboard; reading it is refused (the refusal is
      SwiftTerm's)
- [ ] Hardware keyboard: copy, paste, Command and Option editing (nothing in
      the app; only what SwiftTerm does by itself)
- [~] Offline: input frozen under 重试连接; nothing queued or replayed
- [~] Ended: select, copy all, find, restart, delete
- [ ] Paste in pieces of 8192 bytes; a partial paste is said (a paste goes in
      pieces of 128 KB, and one that does not go says nothing)
- [~] Key bar: main row (Ctrl, Esc, Tab, arrows, Enter, 粘贴), more (Opt,
      ⇧Tab, ⌫, Del, Home, End, PgUp, PgDn, `/ - ~ |`, ^C…^K, ^O, keyboard);
      复制全部, 查找, A−, A+, 跟随系统 (in the page's menu)
- [ ] Key bar: input row (Esc, history of 30, 填入, 发送 ⏎); 换行, space,
      88列宽屏, bottom
- [~] Held keys repeat (260 ms, then 68 ms); Ctrl and Opt are one-shot
- [ ] Full screen
- [ ] Find with ↑ ↓ × (查找 is a sheet that lists the lines with the word; it
      does not mark or step through them in the terminal)
- [~] 链接 sheet with six links
- [ ] 选词 (no words to pick in the sheet)
- [-] Performance readings: path, round trip, echo, frames, KB/s (diagnostics
      only; the UI is kept minimal)
- [~] Sizes 8–20
- [ ] Follows Dynamic Type unless set (an unset size is 13 points)

## 9. Files, preview, Git

- [x] Browse, up, refresh, 新建夹, 上传 (256 KB pieces) (browsing was
      exercised)
- [~] Swipe 下载 (share), 重命名, 删除 (empty folders only)
- [x] Editor with 保存 and unsaved warnings; over 1 MB read only; binary said
      (an edit was saved and checked on disk)
- [x] 预览 / 源码 / 编辑 over one draft
- [ ] Bracket colours
- [~] Preview: path, size, the line referred to, copy, pictures, first 1 MB
- [x] Git: branch, ahead and behind, staged first, swipe 暂存 / 取消暂存 /
      丢弃, diff, commit when something is staged; not a repository, clean
      (status, 全部暂存 and a commit were exercised)
- [-] Push, pull, branches, log: the React Native app has none either

## 10. Settings

- [~] 设备管理
- [x] 主题模式: 跟随系统 / 浅色 / 深色
- [~] 对话字体大小 12–22 (15), with a preview
- [~] 首页近期对话数量 3 / 5 / 8 / 10 (5)
- [x] 快捷指令: two lists, ≤ 24 lines of ≤ 500 characters, defaults
- [-] 设备切换震动: nothing reads it
- [-] `backgroundProgressEnabled`, `overlayProgressEnabled`,
      `sessionActionsHidden`: stored, never used

## 11. Accounts and model sources

- [x] 订阅管理: filters, new login environment, status, plan, quota, 登录
      (opens a terminal), token and credentials for Claude, default, rename,
      sign out, delete (the list was loaded; no action was exercised)
- [~] Old API profiles: editor, 测试 API 连接, 验证 Agent 执行, key
- [~] API 模型源: create, enable, keys, models (search, add, enable, default),
      read the provider's list, tidy old profiles
- [~] Keys go to the computer and are never shown again

## 12. Orchestration

- [x] Runs, active and ended; every 5 s; read only without permission
- [~] Run: progress, counts, gates, 自动运行 / 暂停 / 继续, 完成, 放弃, 删除
- [~] Tasks as 拓扑 or 列表: 派发, 停止, 取消, 重试, open the worker, details
      (拓扑 is the list indented by what each task waits for, not a drawing)
- [x] Graph editor: goal, nodes, dependencies, validation (a run with one task
      was made)
- [ ] Graph editor: undo and redo (80)
- [~] Automation and worker forms
- [~] Templates kept on the phone
- [~] Worktrees: 检查, 摘要, files, 清理; those left by deleted runs

## 13. Voice, connection, storage

- [~] Hold to speak (180 ms), slide up 64 points to cancel; never sends
- [~] iOS 26+: Chinese and English together, on the device; older: Chinese
      (the app needs iOS 26, so there is no older way)
- [~] Auto mode races direct (6 s) and relay (15 s); back-off 400 ms to 8 s
      (here 6.75 s and 15 s, and the back-off goes from 250 ms to 5 s)
- [~] Ping every 15 s, reconnect after 35 s of silence; reconnect on return
      (silence is found after about 25 to 30 s)
- [~] Queue of 50 while offline, in memory: sends, replies to permissions,
      interrupts, policy, end. Never terminal input or new sessions
- [ ] Queue: gates (an answer to an orchestration gate fails when offline;
      Goal gates are not built)
- [ ] Every diagnosis has its own words (setup, relay, reachability) (every
      refusal of the relay reads 中继拒绝了连接 with its code; a first
      connection that fails does not point to the 本地网络 permission; a
      removed device and a failed token read the same)
- [~] Kept on the phone: pairing token, relay ticket and device keys in the
      Keychain; hosts, mode, last host, settings, workspaces, pins, recent
      sessions (200), drafts (7 days), sizes, templates
- [~] Existing pairings carry over: same bundle identifier and Keychain items;
      without the device key every computer must be paired again

## 14. What the daemon must say it can do

Sessions: lifecycle, fork, remote terminal, terminal tail attach, model at
creation, workspace roots, workspace summary, subagent history, attachment
previews. Accounts: agent accounts, API profiles, protocols, validation, model
sources. Orchestration: snapshot, manual, graph, automation, management,
lifecycle, worktrees, `executions.query.v1`, `operations.query.v1`. Others:
`bots.v1`, DeepSeek harness and trajectory. (`src/lib/connection.ts:217-326`)

As of 2026-12-25 the Swift app asks about: fork, workspace roots, subagent
history, agent accounts, both validations, model sources, all of orchestration
but the two queries, and `bots.v1`. It does not ask about lifecycle, remote
terminal, terminal tail attach, model at creation, workspace summary,
attachment previews, API profiles, protocols, the two queries, or the DeepSeek
harness and trajectory: those are used without a check, or not used.

## 15. Haptics

Selection for keys and dividers; light for send and paste; medium for swipes,
interrupt and starting to speak; success for copy, save, upload, delete and
commit; warning before anything destructive.

As of 2026-12-25 these are in the Swift code (`[~]`), with gaps: only some
swipes give the medium one, and the warning comes with most destructive
swipes but not with destructive menu items.

## 16. In the README only

Edge mode and the multi-device home, notification settings and the floating
progress window, settings sub-pages, sorting of devices and directories, the
device carousel, long press on the capsule, the toolbar collapse button, ntfy.

## 17. State after the restore rounds (2026-12-25)

How it was done: the React Native debug build and the native build were driven
with the same steps against one isolated daemon (fake Claude agent, a sample
git project), and the pictures were compared screen by screen, light and dark.
Layout, wording, icons and controls follow `apps/mobile`; the tokens are in
`apps/ios/Prospero/UI/Theme.swift`.

Checked by `apps/ios/UITests/Flows.swift` (nine flows, light and dark): home,
workspace picker, new session, conversation with Markdown, permission,
question, the session menu, terminal, `vi`, files, edit and save, stage and
commit (checked on disk), settings, accounts, assistant, and an orchestration
run from the form to the history.

Compared with pictures, not in the flows: pairing by link (lands on the
computer's page), the computer's page with its chips, swipes and sheets,
connecting and failed, pinned and archived, the progress card, the centred
prompt, the composer with pictures, queueing while busy, agent settings,
archived banner, sub-agent card, terminal colours, full-screen programs,
key bar with the keyboard up, reconnecting, ended terminals, seven kinds of
diff, settings, API model sources, account panels, the assistant's pages.

Written from the old code and never seen, because the test daemon cannot make
the state: the queued-messages panel and the sub-agent rail (the daemon sends
no `messageQueue` / `subagents`), quota bars with real data (decoded from a
sample of `usage.result`), sign-in for Codex / Pi / agy, speech recognition,
the camera, the relay, and importing the old app's pairings on a real phone.

Known differences from the React Native app:

- Web links in answers are blue and open; they were plain text.
- A picture opened from the file list is shown; the old app said "binary".
- `$` in the composer answers at once with "没有匹配项"; the old app waited
  about 8 s for a `chat.complete` the daemon does not have.
- An API source of the chat protocol reads "由 OpenCode 运行" (what the daemon
  does); the old app said Codex.
- The terminal draws `░▒▓` as solid blocks and has one weight of the font.
- The terminal's performance reading has frames and KB/s, not round trip and
  echo.
- Run templates of the old app (its own SQLite) are not carried over.
- On an iPad the app shows a list beside a detail pane; it was not compared
  with the old app there.
- The bottom panels on a phone are drawn by the app over a UIKit probe
  (`UI/Sheets.swift`); look at them again after a system update.

Faster than before, measured in the simulator: an 8 MB coloured `cat` in the
terminal ends at about 324 MB of memory against about 594 MB, and the
conversation no longer redraws for every delta of a streamed answer (at most
once in 33 ms, long answers in lazy pieces).
