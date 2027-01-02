# Native macOS app: renderer parity inventory

> The Electron app was removed from the tree. Paths under `apps/desktop` refer to commit `26512c96`;
> read them with `git show 26512c96:apps/desktop/<path>`.

Source: static reading of apps/desktop (source baseline: commit d949abdd; apps/desktop is unchanged up to 35c526e8). Nothing was run, so runtime behaviour is described as the code reads; anything not confirmed says "unverified".

State, 2026-12-23: `[x]` is built, `[-]` was dropped with its reason, `[ ]` says what is missing. Judged by reading the
Swift code; `perf/` covers the main paths, not every line. Not tried at all: Feishu, real accounts, a real phone or second computer.

Conventions
- Paths are relative to apps/desktop/src/renderer/src. Other roots: main/, shared/, preload/ are under apps/desktop/src; native/ is apps/desktop/native; protocol/ is packages/protocol/src; paths starting with apps/ are from the repository root.
- API names are methods of window.prospero.
- UI texts are quoted in English; every one has a Chinese pair unless marked Chinese-only.
- Size (small, medium, large) is a judgement of native build effort, not a measurement.

Read first
1. The renderer is not the whole app. The Electron main process also owns the bot job queue, the browser engine and the agent bridge to it, remote hosts and their encrypted keys, project tools, notifications and the menu bar item. The daemon has no endpoint for Quick Open's file list, side-by-side diff contents or trash, and projects without a session use Electron for every file and Git operation. All of it needs a native owner; see docs/native-mac-parity-main.md for that side.
2. Data that exists only in Electron's stores is lost without an export: localStorage (section 2) and `remote-hosts.json`, encrypted with Electron safeStorage. Without the latter every remote computer must be paired again.
3. Orchestration and the run graph have no entry point today. Gates, workflow templates and manual delivery therefore have no desktop UI at all.
4. Existing defects are marked "BUG", "Existing bug", "FINDING" or "Existing data loss". Do not port them.

# 1. Screens, panels and dialogs

## 1.1 Shell

### Boot, window and global shell — medium

Sources: main.tsx, boot.css, state.ts, App.tsx (3270-4495), app-shell/AppShellTopbar.tsx, app-shell/WindowsTitlebar.tsx, app-shell/use-navigation-history.ts, locale.tsx, lib/native-overlay.ts, main/index.ts, main/application-menu.ts, shared/window-menu.ts.
Reached from: app launch.

Actions
- [x] Switch top-level view: remote, mobile, workspaces, providers, skills, diagnostics, settings (App.tsx:360-376). Stored legacy values overview/inbox/files/search/git/runs must map to workspaces (App.tsx:381). — built (WindowController.swift)
- [-] Switch shell mode Workspaces / Bots (App.tsx:1708-1743), persisted. — dropped: became a section of the sidebar
- [x] Back / Forward across views, sessions and remote workspaces; 60 entries (app-shell/use-navigation-history.ts:11; App.tsx:4139). — built, 60 entries, settings pages included (AppModel.swift)
- [x] Focus mode: hides the tab rail and sidebar chrome; workspaces view only; persisted; exit button in the sidebar header (App.tsx:4028-4049, 4154, 1705). — built, kept after a restart; exit button at the top right (WindowController.swift)
- [x] Pending new-session draft banner "Continue creating your session after setup": Continue creation / Discard draft, shown in providers and workspaces (App.tsx:4260-4271). — built, shown above the settings, where accounts and sources are set up; ⌘N continues it too (Page.swift, NewSession.swift)
- [x] Session-action error banner with Dismiss (App.tsx:4272). — built (AppModel.swift)
- [-] Skip-to-content link (App.tsx:4211) - native equivalent is full keyboard access and VoiceOver landmarks. — dropped: web only; native accessibility instead
- [x] Window: close hides to the menu bar when `minimizeToTray` is on, otherwise quits the app (main/index.ts:527-543). — built (main.swift)
- [x] Window: size, position and maximized state restored, clamped to a visible display, minimum 760x560 (main/index.ts:267-286, 454-466). — built (WindowController.swift)
- [x] Menu bar item: Open Prospero, Start daemon, Restart daemon (enabled if managed or running), Quit; double-click opens (main/index.ts:597-611). Its labels are Chinese-only today. — built (Attention.swift)
- [x] Second launch focuses the existing window (main/index.ts:249-253). — built (main.swift)
- [x] Quit or reload with unsaved file edits asks Cancel / Discard (main/index.ts:498-502). — built (main.swift)

States
- [x] "Connecting to Prospero…" spinner, "Unable to load Prospero" + error + Retry, "Preparing workspace…" (main.tsx:13-46). — built (Sidebar.swift)
- [x] Dock progress: indeterminate while any session is running or starting, paused-full when approvals/questions are pending, none otherwise (main/index.ts:434-442). — built, a green dot on the Dock icon while an agent works, the badge when something waits (Attention.swift); the dot itself is unverified
- [x] New approval or question: dock bounce plus system notification "Prospero 等待你的处理" with a count (main/index.ts:443-447). Chinese-only. — built (Attention.swift)
- [x] Theme light/dark/system applied live (App.tsx:3582-3595); custom UI font (App.tsx:3597-3604). — built (AppModel.swift)
- [x] Sidebar glass: vibrancy `sidebar`, material stays active when the window is unfocused, hidden-inset title bar (main/index.ts:470-483). — built (WindowController.swift)

API: getSnapshot, subscribeSnapshot, subscribeMenuAction, setMenuLanguage, setWorkspaceTabs, listSessions, startDaemon, updateSettings, browser.subscribeReveal, botAction, swarmAction.

Non-obvious
- State is one snapshot plus diff patches. Patches that arrive before getSnapshot resolves are merged afterwards, and a full patch can bootstrap the UI if getSnapshot fails (state.ts:36-87).
- App launch (and re-showing the window) starts the daemon only if `startDaemonOnLaunch` is set, and refreshes accounts after a successful start (main/index.ts:553-577). An account refresh failure is silent (main/index.ts:614-623).
- The local workspace stays mounted after its first visit so terminals and chat keep state when you look at Settings (App.tsx:4155-4157, 4308-4313). An open swarm pane hides it, it does not unmount it (App.tsx:4337).
- A pending draft re-opens the New session dialog by itself when an account is added or becomes ready (App.tsx:3346-3358).
- The browser can ask to be revealed; an urgent reveal forces workspace mode and view (App.tsx:3699-3707).
- Reported session tabs are shared: the daemon's `workspaceTabs` (by revision) merges tabs opened by other clients, and every open/close/reorder writes back through setWorkspaceTabs (App.tsx:3407-3452).
- Session restore: at most 100 open ids, up to 5 retries at 500 ms x 2^n, unavailable sessions are forgotten (workspace-sidebar-state.ts:10; App.tsx:3492-3544).
- Closing the active tab activates its left neighbour in the same workspace (App.tsx:3664-3684).

Obsolete natively: WindowsTitlebar (returns null on macOS, app-shell/WindowsTitlebar.tsx:14) and openWindowMenu; lib/native-overlay.ts, which only exists because the terminal and browser are native views floating over the DOM; renderer-crash recovery (main/index.ts:518-519).

### Workspace sidebar — large

Sources: App.tsx (478-2254), workspace-sidebar-state.ts, managed-workspaces.ts, WorkspaceHistory.tsx, workspace-session-pager.ts, workspace/session-presentation.tsx, workspace/use-session-unread.ts, workspace/session-status.ts, workspace/chat-branch.ts, AgentLogo.tsx, attention/attention-state.ts, components/ui/sidebar.tsx, hooks/use-mobile.ts.

Actions
- [x] Header: New session (New thread in Bots mode), collapse sidebar, Exit focus (App.tsx:1662-1706). — built, (Sidebar.swift; the exit button is at the top right, as the sidebar is hidden then)
- [x] Needs attention group: only shown with pending approvals, pending questions or an offline daemon. The offline row starts the daemon and is disabled while starting; up to 4 approval and 4 question sessions with counts (App.tsx:1776-1838). — built, offline row in the footer and on the start screen; the mark tells approval from question, every waiting session is its own row (Sidebar.swift)
- [x] Pinned group with Load more and spinner, pages of 24 (App.tsx:1839-1901). — built (Sidebar.swift)
- [x] Swarms group for active swarms that match no project; Archived nested; rows show working/waiting counts (App.tsx:1902-1958). — built, swarms are listed in their workspace, archived ones in its menu; rows show what waits or works (Sidebar.swift)
- [x] Workspaces group: Add workspace; More menu with Archived chats, Add workspace, Expand all, Collapse all, Sort by Recent / Name (App.tsx:1970-2046). — built (Sidebar.swift)
- [x] Session search: 500 chars, 150 ms debounce, daemon query 60 per page, 120 visible cap, Retry; archived chats are included (App.tsx:2047-2140). — built, a click on the note tries again (Sidebar.swift)
- [x] Project row: expand/collapse (persisted), hover "+" for a new session, count badge (hidden on hover, styles.css), pinned mark, "Cleaned" tag for removed worktrees. — built, pinned mark; "Cleaned" belonged to the task worktrees of orchestration 1.11, which has no entry point (Sidebar.swift)
- [x] Project context menu - see section 3. — built (Sidebar.swift)
- [x] Swarm rows nested inside their project. — built (Sidebar.swift)
- [-] Task workspaces: managed worktrees grouped under the parent repo with "N running · N pending" (App.tsx:1620-1654; managed-workspaces.ts:32-112). — dropped: these worktrees were made by orchestration 1.11, which has no entry point any more
- [x] Session row: open, hover Pin and Archive buttons (they replace the status mark, styles.css:1660-1667), context menu - see section 3. — built, "New Session with These Settings" (Sidebar.swift)
- [x] Per-project history: first 6, then pages of 24 with First / Previous / Next / Show fewer, and Retry on failure (WorkspaceHistory.tsx; workspace-session-pager.ts). — built, all at once instead of pages, and "Show fewer" (Sidebar.swift)
- [x] Show more workspaces; Remote workspaces list with error + Retry; empty state "Add workspace". — built (Sidebar.swift)
- [x] Footer "Connections & tools": Remote computers, Mobile, Agents, Skills, Diagnostics (App.tsx:397-403, 2195); Settings; Daemon button (App.tsx:2202-2245). — built (Sidebar.swift)
- [x] Daemon button: opens Settings when running, starts the daemon otherwise. Hover card "Online agents" with sessions per agent and remaining usage % (App.tsx:686-759, 2204-2232). — built (Sidebar.swift)
- [x] Resize: default 240, min 200, max 420 or window-480; dragging below 144 collapses; double-click resets; Left/Right step 10 px, Home/End min/max, Esc cancels a drag (components/ui/sidebar.tsx:31-105, 325-448). — built, arrows, Home, End and Esc (Grip.swift); Esc is unverified
- [x] Bots mode: offline row, bot roster - see Bots. — built (Bots.swift, Sidebar.swift)

States
- [x] Row status: approval/input blink, running "breathes" only when `busySince` is set, unread bounce for completed/idle, terminated; all animation off under Reduce Motion (workspace/session-status.ts:4-16). — built, three beats when a session begins to wait, breathing on the selected tab only: glass that moves without end costs power; nothing under Reduce Motion (Sidebar.swift)
- [x] "Search incomplete; showing loaded sessions only" when the daemon query fails; local matches appear immediately. — built, (Sidebar.swift)
- [x] Auto-collapse at window width <=1080 and expand at >=1320 (workspace-sidebar-state.ts:7-8; App.tsx:3611-3626); below 768 px the sidebar becomes a drawer (hooks/use-mobile.ts:3). — built (WindowController.swift)

API: listSessions, setSessionPinned, setSessionArchived, setSessionUnread, renameSession, renameProject, setProjectPinned, forgetProject, forgetMissingSession, forkSession, createSession, interruptSession, revealPath, openWindowsTerminal, updateSettings (workspaceSort), getUsage, startDaemon.

Non-obvious
- Session order: pending approval/input > unread > active > pinned, then newest. The selected row is deliberately not part of the key, so clicking never reorders the list (workspace-sidebar-state.ts:301-343).
- Projects always list "important" sessions (active, pinned, unread, running) even past the preview limit of 24 (App.tsx:1261-1315). Pinned projects first, then recent or localized name (App.tsx:1221-1251).
- Labels strip the workspace and agent prefix from titles (workspace/session-presentation.tsx:22-44).
- A background completion marks a session unread unless it is visible and the window is focused; focusing the window clears it (workspace/use-session-unread.ts).
- "Remove from list" (forgetProject) has no confirmation (App.tsx:1533).
- `openWindowsTerminal` is misnamed: on macOS it is "Open in Terminal" (App.tsx:1520). Keep it.
- Branch chat names the copy "… · Branch" (App.tsx:4051-4067). "Copy session configuration" creates a new session with the same settings named "… Copy", and refuses if the account is gone (App.tsx:4068-4138).
- Archiving or resuming a session whose native conversation is unknown first opens the link dialog (App.tsx:3980-3998).
- Attention counts for orchestration gates and tasks are computed but not displayed in the sidebar.

### Workspace tabs — medium

Sources: app-shell/WorkspaceTabs.tsx, components/TabStrip.tsx, components/tab-strip-state.ts, app-shell/workspace-tab-ids.ts, workspace/session-tab-labels.ts, App.tsx (3664-3684, 3904-3959).

- [x] Tabs show only sessions of the active workspace, falling back to all (app-shell/workspace-tab-ids.ts:17-22). — built (TabStrip.swift)
- [-] Fixed "Prospero Bot" tab with a model badge. — dropped: Bots are a section of the sidebar
- [x] Session tab: click, middle-click closes, hover Pin and Close; the active tab's Close is always visible (styles.css:1642-1648). — built, pin is in the tab's menu, not on the tab (TabStrip.swift)
- [x] Swarm tab with counts; its Close only hides the pane. — built, working of all members after the name (TabStrip.swift)
- [-] "+" starts a session in the current workspace; right side hosts the active pane's toolbar. — dropped: no "+" beside the tabs, by decision
- [x] Overflow: scroll buttons and an "All tabs" menu; a vertical wheel scrolls horizontally. — built, "All tabs" menu when they do not fit; a plain wheel scrolls sideways, which is unverified (TabStrip.swift)
- [x] Drag reorder: 6 px threshold, edge auto-scroll, drop marker, Esc / blur / lost capture cancels, click suppressed for 250 ms after a drop (components/TabStrip.tsx:100-180). — built, Esc cancels, which is unverified (TabStrip.swift)
- [x] Keyboard: Left/Right (wrap), Home, End select; Delete closes; Shift+Cmd+Left/Right reorders with a spoken position (components/TabStrip.tsx:195-217). — built, as menu commands with shortcuts, because a terminal keeps the keyboard: ⌃⇧⌘←/→ moves with the place spoken, ⌘W closes (MainMenu.swift)
- [x] Duplicate titles are numbered "name · 1" (workspace/session-tab-labels.ts). — built (TabStrip.swift)

Non-obvious: with `bots.v1` the Prospero Bot tab goes to Bots mode; without it, it opens or unarchives a remembered session or silently creates a codex structured YOLO session (App.tsx:3904-3959). The current daemon always reports `bots.v1` (apps/daemon-rs/src/server.rs:4919), so the fallback can probably be dropped (unverified against every supported daemon).

### New session dialog — large

Since 2027-01-02 the native app has no dialog for this. A new session begins on a page of its own (StartPage.swift), which is also what a window without a tab shows: the message field with the workspace above it and the agent, session type, model and approval as menus in it. What is written there is the first message; a terminal opens with Return. Every choice below is there, "(NewSession.swift)" included; New Swarm is in the File menu and the palette only. The form that is left (NewSession.swift) hands work to a child session. Checked by perf/start.py.

Sources: App.tsx (2442-2997), workspace/session-launch-preferences.ts, shared/session-launch-options.ts, model-sources/source-state.ts and source selector, remote-workspaces/AddWorkspaceDialog.tsx (WorkspacePicker), workspace/LaunchModelFields.tsx.
Reached from: Cmd+N, sidebar header, project "+", tab "+", command palette, Quick open on a project without sessions.

- [x] Switch between New session, New workspace (workspace picker) and New Swarm. — built (NewSession.swift)
- [x] Workspace selector grouped into Projects, Worktrees, Remote workspaces; default is explicit project, else the longest matching path of the active session (shared/session-launch-options.ts:141-150). — built, this Mac first, then other computers; worktrees of 1.11 do not exist any more (NewSession.swift)
- [x] Remote workspace: button becomes "Create remote Shell". — built (WindowController.swift)
- [x] Agent: codex, claude, agy, pi, opencode, deepseek, grok, trae, shell. — built (NewSession.swift)
- [x] Session type Conversation (structured) or Agent TUI (pty). DeepSeek is structured only; grok, trae and shell are pty only; an `openai_chat_completions` profile forces structured (workspace/session-launch-preferences.ts:15-20; shared/session-launch-options.ts:124-127). — built (NewSession.swift)
- [x] Sign-in card: subscription login (account count) or API model source; account or source + route selection; opencode also offers "Local OpenCode CLI"; "Manage subscriptions & model sources" stashes the draft and opens that view. — built, "Set Up Accounts…" or "Set Up Sources…" keeps the form; accounts are listed instead of counted (Runtime.swift)
- [x] Model and reasoning effort. — built (Runtime.swift)
- [x] Action approval: Strict, Tiered, Auto (YOLO); PTY sessions keep a separate default (terminalApprovalPolicy). — built, (NewSession.swift)
- [x] Blocker text explains why Create is disabled; the dialog cannot be closed while creating. — built, (NewSession.swift)

States
- [x] "Unable to create session" alert (App.tsx:2708-2716) — built (NewSession.swift)
- [x] Blockers: choose a workspace, remote workspace unavailable, loading model sources, choose a source and model, account cannot launch this type, loading models (App.tsx:2619-2633) — built, reading the models does not block, the default works without them (NewSession.swift)
- [x] "No subscription accounts (switch to API model source above)" (App.tsx:2892-2896) — built (Runtime.swift)
- [x] "This account supports conversation sessions only." (App.tsx:2846) — built (Runtime.swift)
- [x] Approval select disabled with "This terminal uses the CLI's own approval configuration." (App.tsx:2946, 2958) — built, (NewSession.swift)
- [x] No workspace yet: "Add your first workspace" (App.tsx:2759-2764) — built, (NewSession.swift)
- [x] Creating: fields disabled, "Creating your session…" (App.tsx:2969-2984) — built (NewSession.swift)

Accounts are refreshed each time the dialog opens (App.tsx:2539).
API: createSession, accountAction (`agent.accounts.list`, App.tsx:2539), modelSourceAction (`bind`, before createSession), getLaunchModels; the workspace picker's calls are listed under Remote workspaces.
Non-obvious: last agent and type per agent are remembered, as is the last source route (section 2). The `botMode` variant of this dialog is dead: its opener is passed to the sidebar only as an unused prop (App.tsx:797, 3777-3778).

### Command palette and Quick open — small

Sources: App.tsx (2999-3265); file quick open is project-tools/QuickOpenDialog.tsx.

- [x] Cmd+K command mode: go to each view, Open Settings, New Session, New Swarm (also typed `/swarm`); once you type, up to 12 matching sessions. — built, (Palette.swift)
- [x] Quick mode: projects (opens the most recent session, or New session if none) and all sessions. — built (Palette.swift)
- [x] Max 60 results, arrows wrap, Enter, Esc, hover selects. — built, (Palette.swift)

Non-obvious: two handlers claim Cmd+P. The focused workspace opens the project file finder (workspace/WorkspacePane.tsx:334-337); App opens the project/session switcher when nothing handled the key first (App.tsx:3965). Order depends on listener registration, so pick one rule natively: file finder when a workspace pane is focused, switcher otherwise.

### Rename, archive and link dialogs — small

Sources: App.tsx (2256-2434), ArchivedChatsDialog.tsx, NativeSessionBindingDialog.tsx, TimelineBodyDialog.tsx.

- [x] Rename workspace (80 chars) and rename session (120 chars); Enter saves, ignored during IME composition. — built (AppModel.swift)
- [x] Archived chats: 100 per page, View history, Resume, Show more, Retry. — built, "Show More" and "Try Again" (Palette.swift)
- [x] Link native conversation: searchable candidates (250 ms debounce); archiving offers "Archive without linking" / "Link, stop and archive"; resuming offers "Resume without linking" / "Link and resume". — built (LinkForm.swift)

API: renameProject, renameSession, listSessions, setSessionArchived(id, archived, nativeId), nativeConversationCandidates.

### Needs attention (sidebar + workbench) — small
Sources: attention/attention-state.ts
Reached from: sidebar section (App.tsx:943,1776-1835), workspace home (workspace/WorkspacePane.tsx:50-51,96-135)
Actions:
- [x] Sidebar: collapsible "Needs attention" + count; "Daemon offline · Reconnect"; up to 4 approval and 4 question sessions, click opens (App.tsx:1792-1832) — built, (Sidebar.swift)
- [x] Workbench: same with up to 3 each and "Daemon is offline"/"Reconnect" (workspace/WorkspacePane.tsx:104-133) — built, (StartView.swift)
API: startDaemon
Non-obvious:
- Count = max(reported count, 1 if status is waiting); ended sessions excluded (attention/attention-state.ts:9-25)
- Header number counts sessions + offline, row badges count requests
- Computed gates, tasks, counts, total, context are not consumed by either caller (grep of "attention." in renderer .tsx: only approvalSessions/questionSessions)

### Toast notifications — small
Sources: notifications/DesktopToasts.tsx, notifications/notifications.ts, notifications/notifications.css
Reached from: wraps the whole app (main.tsx:46)
Actions:
- [-] "Dismiss notification" X, swipe right to dismiss (notifications/DesktopToasts.tsx:24,27) — dropped: no toasts: what happened is said where it happened, or by the system's notifications
States:
- [-] Kinds error/warning/reminder; default titles "Action failed"/"Attention"; error 12 s, others 8 s (notifications/DesktopToasts.tsx:13,25); max 3 visible (notifications/DesktopToasts.tsx:33); top right under the title bar, 360px (notifications/notifications.css:1) — dropped: no toasts: what happened is said where it happened, or by the system's notifications
API: none. Sources: reportError (state.ts:91), daemon lastError (App.tsx:3270), unread bot notices (App.tsx:3824-3833; also a web Notification when the window is hidden and permission is granted, App.tsx:3834-3836), chat errors/approvals (ChatPane.tsx:1362,1365), native terminal (NativeTerminalPane.tsx:83), any unhandled rejection except AbortError (notifications/DesktopToasts.tsx:15-22)
Non-obvious:
- Same key (or kind+message) suppressed for 30 s, even after dismissal; 100 keys kept (notifications/notifications.ts:4-16); up to 3 queued before mount (notifications/notifications.ts:22-28)
- OS-level attention is separate and in main: when pending approvals+questions increase => Dock bounce + system notification "Prospero 等待你的处理" (Chinese only) (main/index.ts:434-447); Dock progress bar while sessions run (main/index.ts:435-442)
- Proactive bot messages also try a web Notification when the window is hidden (App.tsx:3812-3840), but the app denies every web permission (main/index.ts:521-522), so it probably never appears (unverified at runtime). Use a real system notification natively.

### Appearance system — medium
Sources: design-system/tokens.css, design-system/appearance.ts, design-system/icons.tsx, shared/window-appearance.ts, chat/use-conversation-font.ts
Reached from: main.tsx:43-44 at boot; Settings > Appearance
States:
- [x] Light/dark x crystal/mist/quartz x glass/solid (design-system/tokens.css:1,153,256,281,319,350,392) — built (Theme.swift)
- [x] Reduce Transparency or Increase Contrast forces opaque surfaces (shared/window-appearance.ts:8-19; styles.css:1319-1350); macOS vibrancy material "sidebar" only when neither is set (main/index.ts:418-419) — built (Theme.swift)
Non-obvious:
- Base type: caption 12, small 13, body 14, lead 15, chat 16; motion 120/170/200/110 ms; radii 8/12/16 (design-system/tokens.css:5-15,135-137)
- Accents: crystal light #2d5bd0 / dark #8eaeff; mist #5248d4 / #aba5ff; quartz #9e4b3b / #efa898 (design-system/tokens.css:37,179,261,293,326,362)
- Theme also sets nativeTheme so system menus/dialogs follow (main/index.ts:402-403)
- About 34 semantic icon names map to lucide glyphs; native needs an SF Symbols map (design-system/icons.tsx:3-37)
- Conversation font size and appearance broadcast live through window events (chat/use-conversation-font.ts:9-24; design-system/appearance.ts:86-98)

## 1.2 Workspace, terminal and dock

### Workbench (no session selected) — medium
Sources: workspace/WorkspacePane.tsx:38-227
Reached from: App.tsx:4338 renders WorkspacePane; shown when there is no active session (workspace/WorkspacePane.tsx:448, 646)
Actions:
- [x] "New session" with a shortcut hint (⌘N; the key itself comes from the app menu, main/application-menu.ts:35) (workspace/WorkspacePane.tsx:84-88) — built (WindowController.swift)
- [x] "Add workspace" (workspace/WorkspacePane.tsx:89-92) — built, "Choose Folder…" while there is none, else in the sidebar (StartView.swift)
- [x] Daemon row "Daemon is offline" / "Connecting to local daemon…": click calls startDaemon, disabled while starting (workspace/WorkspacePane.tsx:103-115) — built, (StartView.swift)
- [x] Attention rows, open the session: max 3 "N approval", max 3 "N reply" (workspace/WorkspacePane.tsx:116-133) — built, up to 6 (StartView.swift)
- [x] Active / recent session rows, max 6 (workspace/WorkspacePane.tsx:52-68, 138-167) — built, (StartView.swift)
- [-] Workspace row, max 8: opens that workspace's newest session, or New session if it has none (workspace/WorkspacePane.tsx:69-72, 189) — dropped: the sidebar beside it lists the workspaces; twice would be clutter
- [-] "+" on a workspace row: "New session in X" (workspace/WorkspacePane.tsx:200-209) — dropped: on the row in the sidebar, which is beside it
- [x] "Choose folder" when there are no workspaces (workspace/WorkspacePane.tsx:214-221) — built, (StartView.swift)
States:
- [x] Attention section only if approvals+questions > 0 or daemon not running (workspace/WorkspacePane.tsx:96) — built (Sidebar.swift)
- [x] Offline subtitle is daemon.lastError, else "Click to reconnect local runtime" (workspace/WorkspacePane.tsx:112) — built, (StartView.swift)
- [x] Empty recent-sessions hint (workspace/WorkspacePane.tsx:163-165); empty workspaces (workspace/WorkspacePane.tsx:214-221) — built, (Sidebar.swift)
API: startDaemon, platform
Non-obvious:
- Shows active sessions (running/starting/waiting_approval/waiting_input) if any, otherwise recent; excludes bot and archived sessions; pinned/unread sort (workspace/WorkspacePane.tsx:52-68)
- Row tag is Shell / TUI / Chat (workspace/WorkspacePane.tsx:155). Workspace name uses projectAliases keyed by lowercased path (workspace/WorkspacePane.tsx:177)
- Header counts are totals, not the truncated row counts (workspace/WorkspacePane.tsx:51, 172)

### Session layout (session + dock, no-session project view) — large
Sources: workspace/WorkspacePane.tsx:229-504, workspace/dock-state.ts, workspace/DockSlot.tsx
Reached from: WorkspacePane, one instance per visible or retained session
Actions:
- [x] "Current project" select, no session only; topbar variant shows it only with more than 1 project (workspace/WorkspacePane.tsx:418-435) — built, the name of the project in the tools gets a menu when no session is in front and there are several; unverified
- [x] "Toggle tools", disabled without a root (workspace/WorkspacePane.tsx:426, 437) — built (TabStrip.swift)
- [x] ⌘⇧F Search, ⌘⇧B Browser, ⌘P Files + Quick Open (needs a root) (workspace/WorkspacePane.tsx:323-339) — built (MainMenu.swift)
- [x] Dock resizer: drag; double-click = default 560; Esc cancels; Home = min, End = max, ←/→ ±20 (workspace/WorkspacePane.tsx:452-492) — built, (Grip.swift); Esc is unverified
- [x] Expand/restore dock: target is min(max, max(720, 65% of available)) (workspace/WorkspacePane.tsx:364-368) — built (ToolsPanel.swift)
States:
- [x] "Loading session…" (workspace/WorkspacePane.tsx:447) — built, "Loading the session…" after 0.4 s without anything to show; unverified
- [x] Narrow window: dock becomes a right-side sheet (workspace/WorkspacePane.tsx:496-501) — built (WindowController.swift)
- [x] Focus mode hides toolbar and dock; a pty using the fallback view keeps a floating mouse toggle (workspace/WorkspacePane.tsx:278, 293, 446) — built (WindowController.swift)
API: browser.subscribeReveal, platform
Non-obvious:
- View choice: no session → workbench; pty → native or xterm; else ChatPane. Keyed by session id + nativeSession.runtimeId, so a restarted runtime makes a new view (workspace/WorkspacePane.tsx:448)
- A native terminal stays mounted when its live session ends, so the last screen remains readable (workspace/WorkspacePane.tsx:279-286)
- Opening any tool leaves focus mode (workspace/WorkspacePane.tsx:313)
- Agent browser reveal opens the dock only in the focused pane; an inactive workspace reacts only when urgent (workspace/WorkspacePane.tsx:340-344)
- Dock width: auto = 48% of available until the user resizes, then saved (workspace/WorkspacePane.tsx:240, 357-363). Limits 320–1200, workspace keeps 420 (workspace/dock-state.ts:7-10)
- Dock content stays alive once visited and survives the inline/sheet switch (workspace/WorkspacePane.tsx:263-269, 502)
- dispatch.worktreePath overrides session.cwd as the tools root (workspace/WorkspacePane.tsx:237-239)
- Dock state is per session; the no-session view uses id "local-project-tools" (workspace/WorkspacePane.tsx:236)

### Split view and retained terminals — medium
Sources: workspace/WorkspacePane.tsx:526-669, workspace/pane-layout-state.ts, workspace/retained-terminals.ts
Reached from: "Split sessions" in the session menu
Actions:
- [x] "Split sessions": needs another open tab and no current split; opens the first other tab (workspace/WorkspacePane.tsx:606) — built, "Split With" lists the other sessions (TabStrip.swift)
- [x] "Split session" select; "Close split view" (workspace/WorkspacePane.tsx:591-597) — built, "Split With" and "Move to Its Own Tab" (TabStrip.swift)
- [x] Splitter: drag; double-click = 50; Esc cancels; Home 25, End 75, arrows ±5 (workspace/WorkspacePane.tsx:609-645) — built, (Grip.swift); Esc is unverified
- [x] Click or focus in a pane makes it the focused pane and clears its unread mark (workspace/WorkspacePane.tsx:564-568) — built (PaneHost.swift)
States:
- [x] Stacks vertically under 900 px stack width (workspace/WorkspacePane.tsx:555, workspace/pane-layout-state.ts:1-4) — built, terminal.py
API: setSessionUnread
Non-obvious:
- Split is in memory only. Selecting the split peer's tab swaps the panes (workspace/pane-layout-state.ts:40-49); closing puts focus on the active session (workspace/pane-layout-state.ts:93-102)
- Up to 24 most-recent terminals stay alive but hidden (workspace/retained-terminals.ts:2, workspace/WorkspacePane.tsx:541-545, 601-607). Chat panes are not retained this way
- Unfocused pane is dimmed to .72, focused has a top accent (workspace/workspace.css:83-84)

### Session toolbar — medium
Sources: workspace/SessionToolbar.tsx, workspace/TerminalMouseToggle.tsx
Reached from: workspace/WorkspacePane.tsx:394. Merged into the window topbar unless split (workspace/WorkspacePane.tsx:390)
Actions:
- [x] Model source switcher, API-profile pty sessions only (workspace/SessionToolbar.tsx:43, 47) — built (AppModel.swift, TabStrip.swift)
- [x] Stop current turn: running/starting/waiting_input/waiting_approval; no confirmation (workspace/SessionToolbar.tsx:48) — built, for every running program; hidden for a shell at its prompt, where the menu still has it (TabStrip.swift; workbench.py)
- [x] Resume: archived, or an ended pty (workspace/SessionToolbar.tsx:49) — built (PaneHost.swift)
- [x] Browser toggle; Tools toggle; Focus mode (⌥⌘F) (workspace/SessionToolbar.tsx:50-52) — built (TabStrip.swift)
- [x] "⋯" menu, full entries in section 3 (workspace/SessionToolbar.tsx:53-66) — built, terminal.py
States:
- [x] One action at a time; controls disable while busy (workspace/SessionToolbar.tsx:24-35) — built, archiving and resuming cannot be started twice; the items are disabled meanwhile; unverified
- [x] Error bar with "Dismiss"; success is announced to screen readers only (workspace/SessionToolbar.tsx:73-74, 91-92) — built (AppModel.swift, TabStrip.swift)
- [x] Split variant also shows status mark, path, "agent · Shell/TUI/Chat", model (workspace/SessionToolbar.tsx:78-88) — built, no heading over a pane, as asked for less chrome; the tab's tooltip says name, status, path, agent, kind and model of every pane, and the "…" menu those of the focused one
API: interruptSession, setSessionArchived, openWindowsTerminal, revealPath, platform
Non-obvious:
- "Open in external terminal" calls openWindowsTerminal on Mac too (workspace/SessionToolbar.tsx:57): name is misleading, do not drop
- Archive has no confirmation (workspace/SessionToolbar.tsx:65)
- Terminal control entries need connected, not syncing, not exited (workspace/SessionToolbar.tsx:36-39)
- Button labels hide at topbar ≤680 px; path hides at narrow widths (workspace/workspace.css:167-174, 260-283)

### Native terminal (Ghostty) — large
Sources: NativeTerminalPane.tsx, main/native-ghostty.ts, main/threaded-ghostty.ts, native/ghostty/ghostty.mm, native/ghostty/config, terminal-stream-controller.ts
Reached from: workspace/WorkspacePane.tsx:448. Requires darwin, pty, terminalMode "events", non-read-only status (NativeTerminalPane.tsx:23-25). Read-only statuses are all ended ones plus "idle" (shared/session-state.ts:38-41)
Actions:
- [x] ⌘C copy, ⌘V paste, ⌘A select all (native/ghostty/ghostty.mm:458-462) — built (TerminalView.swift)
- [x] ⌘F find, ⌘⇧F project search, ⌥⌘F focus mode (native/ghostty/ghostty.mm:466-470) — built (TerminalView.swift)
- [x] Shift+Enter sends CSI 13;2u for every agent (native/ghostty/config:40-41) — built (TerminalView.swift)
- [x] Right-click menu: Copy (needs selection), Paste (not read-only); English only (native/ghostty/ghostty.mm:406-414) — built (TerminalView.swift)
- [x] Paste order: copied files as shell-escaped paths; then image; then text (native/ghostty/ghostty.mm:446-454) — built (TerminalView.swift)
- [x] Multi-line paste alert "Paste multiple lines?" Cancel / Paste; English only (native/ghostty/ghostty.mm:787-798) — built (TerminalView.swift)
- [x] Image paste: saves the image, inserts its path; needs control and a supported agent (NativeTerminalPane.tsx:240-270) — built (TerminalView.swift)
- [x] Links open externally after URL normalisation (main/native-ghostty.ts:201-206) — built (Ghostty.swift)
- [x] Find bar: live search, Enter next, Shift+Enter previous, Esc close, ↑ ↓ × (NativeTerminalPane.tsx:523-536) — built (FindBar.swift)
- [x] Request / Take over / Release control, Reconnect: from the session menu (NativeTerminalPane.tsx:509-518) — built, Request, Take and Release Control, Reconnect in the "…" and the context menu; terminal.py (taking over from another client: workbench.py)
States:
- [x] Disconnected banner covering the pane: "Reconnect", "Built-in view" (NativeTerminalPane.tsx:537-545) — built (TerminalView.swift)
- [x] Connected but observing: read-only, input rejected (main/native-ghostty.ts:783) — built (TerminalView.swift)
- [-] "Loading terminal…" while the fallback view loads (NativeTerminalPane.tsx:520) — dropped: obsolete, there is one terminal and no fallback view
- [-] Falls back to xterm on matching open errors (NativeTerminalPane.tsx:213) — dropped: obsolete, there is one terminal and no fallback view
API: nativeTerminal.available/open/update/close/action(acquire|takeover|release)/search/searchStep/inputText/subscribeState/subscribeError/subscribeFocus/subscribeShortcut, saveTerminalClipboardImage
Non-obvious:
- Auto-reconnect: 3 tries at 600 ms × n, then banner (NativeTerminalPane.tsx:115-144)
- Hidden terminals suspend their stream after 30 s and resume with a snapshot, keeping prior control intent (main/native-ghostty.ts:94, 591-652)
- History gap resyncs automatically here; xterm asks the user (main/native-ghostty.ts:491-511)
- PTY is not resized during window resize (80 ms settle) or sidebar animation (260 ms). This prevents full TUI redraws; keep it (NativeTerminalPane.tsx:377-418)
- Session switch keeps the old surface up 34 ms after the new one shows, so no blank frame (main/threaded-ghostty.ts:12, 105-133). Transport runs on a worker thread (main/threaded-ghostty.ts:40)
- Input ACK timeout 30 s (main/native-ghostty.ts:91); input queue 256 KB / 128 operations (main/native-terminal-operation-queue.ts:8-9); "busy" errors are suppressed in the UI (NativeTerminalPane.tsx:82)
- IME: preedit, commit and candidate position are hand-written, including commit-while-still-composing (native/ghostty/ghostty.mm:491-545, 577-615). Reuse this file rather than rewrite it
- Holding ⌘N/W/K/B/P/F does not repeat (native/ghostty/ghostty.mm:487)
- Clipboard: apps may write (OSC 52), reads denied (native/ghostty/config:33-34)
- Pasted images: max 20 MB, saved as userData/terminal-attachments/<sessionId>/<uuid>.png, mode 0600 (main/index.ts:1176-1194). Native needs a location for these
- Existing mismatch: settings allow font size 8–48 (shared/desktop-settings.ts:60) but native accepts 8–40 (main/native-ghostty.ts:659). From the code, 41–48 fails to open, retries 3 times and ends on the disconnected banner, because the message does not match the xterm fallback rule (NativeTerminalPane.tsx:213-222). Not run
- Font size/family change re-opens the surface (NativeTerminalPane.tsx:238)
- Native focus also moves split focus (NativeTerminalPane.tsx:455-469)
- Gaps versus xterm today: ⌘K opens the Command Palette (main/application-menu.ts:59) while xterm uses it to clear, so native must pick one; no ⌘←/→/⌫ line editing (config clears all keybinds, native/ghostty/config:36), no "No matches" feedback, no visible status strip. No file drop in either terminal (no registerForDraggedTypes, performDragOperation, onDrop or dataTransfer found)

### Fallback terminal (xterm) — large
Sources: TerminalPane.tsx, terminal-*.ts
Reached from: workspace/WorkspacePane.tsx:448 (ended or legacy sessions), NativeTerminalPane.tsx:520, workspace/DockTerminal.tsx:56 (always)
Actions:
- [x] Copy, paste, find, select all, clear and line-editing keys: see section 3 (TerminalPane.tsx:94-125, 599-651) — built, Clear in the context menu (⌘K is the command palette, as in the old main menu); ⌘ and ⌥ with arrows, ⌘⌫, ⌘⌦, ⇧Insert; keys unverified until the front test ran
- [x] Context menu Copy / Paste (TerminalPane.tsx:1198-1202, main/index.ts:1195-1201) — built (TerminalView.swift)
- [-] Find bar; "No matches" toast; matches marked in the scrollbar (TerminalPane.tsx:1114-1129, 1177-1197) — dropped: Ghostty tells how many matches there are and marks them in the text, not where they are in the history; the bar says "n / m" and steps through them
- [x] Status strip buttons: Resume, Reload screen / Reconnect, Request control, Take over, Release control (TerminalPane.tsx:1176) — built, terminal.py
- [x] ⌘-click opens a link even in app-mouse mode (terminal-mouse.ts:227-272) — built (TerminalView.swift)
- [x] Mouse mode "Select text" / "App mouse"; in app-mouse mode hold ⌥ to select (workspace/TerminalMouseToggle.tsx:5-20) — built, one switch for all terminals, in the "…" and the context menu; holding ⌥ selects while a program has the mouse (⌥ unverified)
States:
- [x] "Session ended · Read only", "Observing · Read only", "Live terminal", "Syncing", "Stream disconnected" (TerminalPane.tsx:1176) — built (PaneHost.swift)
- [x] History gap or epoch change needs an explicit "Reload screen" (TerminalPane.tsx:1143-1159) — built (TerminalStream.swift)
- [x] Toast "Earlier terminal history was truncated…" (TerminalPane.tsx:982-985) — built, said for 6 s in the bar of the terminal; unverified
- [x] Blocked-input toasts: ended / observing / not ready (TerminalPane.tsx:573-578) — built (TerminalView.swift)
- [x] Hidden until the first frame is drawn (TerminalPane.tsx:1198) — built (TerminalView.swift)
API: openTerminalStream, getSessionView, cancelSessionView, interact (term.input, term.resize), setSessionArchived, openTerminalContextMenu, writeClipboard, saveTerminalClipboardImage, openExternal
Non-obvious:
- Two transports: binary stream, else 20 s long poll with 900 ms error retry (TerminalPane.tsx:898-1097). Ended sessions use a static read (TerminalPane.tsx:786-794), so native still needs a read-only viewer for ended and legacy sessions
- Scrollback 10,000 (TerminalPane.tsx:433-464). Resize debounce 80 ms (TerminalPane.tsx:690-697). Grid clamp 20–500 × 5–300 (TerminalPane.tsx:202-210)
- Input batched 4 ms / 8192 chars (terminal-input-buffer.ts:10-11); ACK sent only after the write is committed (terminal-stream-controller.ts:247, 336)
- The app suppresses terminal query replies because the daemon answers them (terminal-events.ts:14-17); a native parser must do the same
- Character widths follow the daemon's tables (terminal-unicode.ts:1-3)
- Shift+Enter differs by agent: claude ESC CR, others CSI 13;2u (terminal-agent-input.ts:6-11)
- Reading position and find text kept in memory per session, 64 sessions (workspace/terminal-reading-state.ts)
- Right-click selects the word (TerminalPane.tsx:433-464); visual bell flash 170 ms (TerminalPane.tsx:666-671); OSC 52 writes up to 8 MB, reads ignored (TerminalPane.tsx:652-665); clipboard text is cut at 4,000,000 characters (main/index.ts:1290-1295)
- Find bar and status strip are overlays, so they never change the row count (styles.css:1214-1222, workspace/terminal-status.css:1-3)

### Tools dock: tab strip, Task, Execution, Trajectory — medium
Sources: workspace/ContextDock.tsx, workspace/ContextTabs.tsx, workspace/dock-state.ts, components/TabStrip.tsx
Reached from: workspace/WorkspacePane.tsx:502
Actions:
- [x] Tabs: Files, Search, Task, Git, Browser, Swarm, Execution, Terminal, Trajectory; open file tabs share the strip (workspace/ContextTabs.tsx:11-20) — built (ToolsPanel.swift)
- [x] Click, middle-click or X to close, drag to reorder (workspace/ContextTabs.tsx:19-25) — built, (ToolsPanel.swift); dragging is unverified
- [x] "+" Open tool tab; Expand / Restore dock width (not in sheet mode); Hide tools (workspace/ContextTabs.tsx:29-31) — built (ToolsPanel.swift)
- [x] Execution: "Open workspace" reveals the folder (workspace/ContextDock.tsx:61-68, 86) — built (DetailsView.swift)
- [x] Retry on load errors; "Open task" when all tabs are closed (workspace/ContextDock.tsx:79, 88) — built, Details says what failed and offers "Try Again" (unverified); closed tools are opened with +
States:
- [x] "Add a workspace to browse its files." without a root (workspace/ContextDock.tsx:71-73) — built (ToolsPanel.swift)
- [x] "Loading task…", "No linked task" (workspace/ContextDock.tsx:83-85) — built (DetailsView.swift)
- [x] "Tool tabs are closed. Tasks and terminals keep running." (workspace/ContextDock.tsx:88) — built (ToolsPanel.swift)
API: getUsage, getOrchestrationTask, revealPath
Non-obvious:
- Closing a tab only hides it (workspace/ContextTabs.tsx:25); closing the active one selects its left neighbour (workspace/dock-state.ts:64-68)
- Defaults: files/search/diff, dock hidden (workspace/dock-state.ts:27-29). Trajectory only for structured deepseek, which has its own defaults (workspace/dock-state.ts:31-36)
- Full task spec is fetched only when truncated (workspace/ContextDock.tsx:52-60)
- Terminal, browser and swarm stay alive after first visit (workspace/ContextDock.tsx:33-35, 74-76)
- With file tabs open, Files/Search/Git tabs shrink to icons; tab close is hover-only (workspace/workspace.css:218-221, 231-233)
- Trajectory content is supplied by ChatPane (workspace/ContextDock.tsx:78)

### Dock terminal — small
Sources: workspace/DockTerminal.tsx, workspace/shell-session.ts
Reached from: ContextDock Terminal tab
Actions:
- [x] Mouse toggle; "Recreate terminal" on error or when the shell ended (workspace/DockTerminal.tsx:54) — built, the same switch in the context menu
States:
- [x] "Connecting workspace terminal…"; "Terminal session no longer exists" (workspace/DockTerminal.tsx:49-56) — built (ShellView.swift)
API: listSessions, createSession({agent: shell, kind: pty, approvalPolicy: standard}) (workspace/shell-session.ts:32-50)
Non-obvious:
- One shell per root, reused across sessions and restarts; concurrent opens share one request; 32 remembered (workspace/shell-session.ts:4-50)
- Always xterm, never Ghostty (workspace/DockTerminal.tsx:10). Closing the tab does not kill the shell

## 1.3 Chat

### Chat pane — large

Sources: ChatPane.tsx, chat-events.ts, chat/*, timeline-controller.ts, use-paged-timeline.ts, request-queue.ts, page-request.ts, components/ui/message-scroller.tsx.
Reached from: any structured session tab, bot threads, swarm member inspector. Rendering rules are in section 4.

Actions: timeline
- [x] Page through history: "Older records", "Newer records", "Jump to latest", spinner, "Reload" after an error (ChatPane.tsx:1741-1747) — built (ChatView.swift)
- [x] Window controls inside the loaded page: "View N earlier events", "Showing a-b with N newer events", "View newer events", "Jump to latest", floating scroll button (ChatPane.tsx:1076-1126) — built (ChatView.swift)
- [x] Conversation rail: one marker per turn, click or Up/Down/Home/End jumps (chat/ConversationRail.tsx:30; ChatPane.tsx:1017-1034) — built, click, accessibility steps (rich.py) and "Previous/Next Question" in the menu bar (unverified); shows the part around the current question
- [x] Turn process: "In progress" / "View process" pill with step count, "Show earlier activity" +120 (chat/ConversationTurn.tsx:105-113) — built (ChatTurn.swift)
- [x] "Result files" buttons open project files (chat/ConversationTurn.tsx:63-70) — built, files the final answer links to, only existing ones inside the project; rich.py
- [x] "Turn changes": per-file diffs, 400 lines, then +1,000 or the rest, "Open file" (chat/ConversationTurn.tsx:20-59, 71-85) — built (ChatTurn.swift)
- [x] Copy a code block (chat/MarkdownContent.tsx:65-75). There is no "copy message" action in this view — built (ChatText.swift)
- [x] Links: project files open in project tools, everything else externally (chat/MarkdownContent.tsx:227-232) — built (ChatText.swift)
- [x] Tool card: "View output" when there is more (ChatPane.tsx:112-123) — built (ChatTurn.swift)
- [x] "Read full content" on any truncated record except tools (ChatPane.tsx:912) — built (ChatView.swift)
- [x] Subagent card: "View execution details", or "Open child session" for a dispatched session (ChatPane.tsx:897-900) — built (ChatTurn.swift)
- [x] Permission card: Reject, Allow for session, Allow once (ChatPane.tsx:125-143) — built (ChatTurn.swift)
- [x] Question card: per question single or multiple choice, optional "Other answer" (masked if secret); Cancel questions, Submit answers (ChatPane.tsx:83-110) — built (ChatTurn.swift)

Actions: composer
- [x] Enter sends, Shift+Enter newline, nothing while an IME is composing (ChatPane.tsx:1696-1710; chat-events.ts:96-111) — built (Composer.swift)
- [x] Attach images by button or paste; remove a pending image (ChatPane.tsx:1540-1583, 1690-1695, 1879) — built (Composer.swift)
- [x] `$` skill suggestions: Up/Down, Enter, Esc, hover, click (ChatPane.tsx:1439-1463, 1584) — built (Composer.swift)
- [x] Queue / Steer while the session is busy (ChatPane.tsx:1323, 1507, 1881) — built (Composer.swift)
- [x] Queued messages: "Guide now" and remove (ChatPane.tsx:1600-1618, 1879) — built (Composer.swift)
- [x] Model switcher (see Model switching) — built (ChatView.swift)
- [x] "Options" panel: agent mode from the engine's list, approval policy Strict / Tiered / Auto, "Cross-model child" (ChatPane.tsx:1881) — built (ChatView.swift)
- [x] "Archived · Resume chat": the composer stays visible but disabled (ChatPane.tsx:1486, 1881) — built (ChatView.swift)
- [x] Bot threads replace the timeline with the views described under Bots; Feishu threads have no composer, only error banners (ChatPane.tsx:1816-1877) — built (BotView.swift)

States
- [-] Empty: generic "Start collaborating with X", bot identity, or main-bot text with up to 6 project chips that prefill a dispatch instruction (ChatPane.tsx:1037-1075, 1348-1357) — dropped: no hero for an empty Bot chat; an empty chat shows one line instead
- [x] "Session connection interrupted" and "Session action failed" banners (ChatPane.tsx:1874-1879) — built (ChatView.swift)
- [x] "Processing image i/n…", sending, "The message was accepted, but the agent failed: …" (ChatPane.tsx:1514-1516, 1880) — built, "Sending n pictures…" while they are sent (unverified); the failure itself is an entry in the conversation
- [x] Attachment errors: count, type, name length, size, total (ChatPane.tsx:1548-1557) — built (Composer.swift)
- [x] Turn footer: "Turn complete", "Turn failed", "Turn stopped", or "… without a final answer" (chat/ConversationTurn.tsx:115-117) — built, rich.py
- [x] Permission "Resolved", question "Answered" (ChatPane.tsx:109, 142) — built (ChatTurn.swift)
- [x] Toasts for the newest agent error and for waiting approval/input (ChatPane.tsx:1358-1366) — built, agent errors notify once (unit test); the system notification itself is unverified

API: readTimeline, readTimelineChanges, lookupTimeline, cancelSessionPage; interact with chat.send, permission.respond, question.respond, approval.policy.set, chat.queue.remove, chat.queue.guide; getSubagentEvents, getAgentModes, setAgentMode, getSkillSuggestions, setSessionArchived, writeClipboard, openExternal; legacy only: getSessionView, cancelSessionView, getToolOutput.

Non-obvious
- Structured sessions from the Rust runtime are always `historyMode: "paged"` (main/rust-runtime.ts:356). The 20 s getSessionView long poll (ChatPane.tsx:1479-1484) serves the legacy daemon only.
- The paged path never fills several parts of this UI: see "What the current daemon path delivers" in section 4.
- Goal button: `onOpenGoal` has no caller, so it never shows (ChatPane.tsx:1331, 1881). Dead.
- Drafts: 20,000 chars, 40 sessions, 7 days (chat-events.ts:37-39), saved 180 ms after typing (ChatPane.tsx:1396-1402). Attachments live in memory only, for up to 200 sessions (ChatPane.tsx:1132-1172).
- A failed send restores text and images ahead of anything typed meanwhile, also when the user has moved to another session (ChatPane.tsx:1517-1535; chat-events.ts:151-159). Leaving the pane mid-send keeps the draft (ChatPane.tsx:1403-1411).
- Image limits: 6 per message, 5 MB each, 10 MB total, JPEG/PNG/GIF/WebP, name 200 chars (chat-events.ts:40-64).
- Pasting rich text that merely carries a thumbnail stays a text paste; files copied in Finder paste as images (ChatPane.tsx:1188-1231).
- The attach tooltip promises drag and drop (ChatPane.tsx:1881), but no renderer file handles `drop` (grep). Implement it natively.
- Approval policy is optimistic and reverts on failure (ChatPane.tsx:1586-1599); the default shown is Tiered (ChatPane.tsx:1311-1315).
- Submit needs an answer to every question of the card (ChatPane.tsx:92).
- "Cross-model" cards are recognised by Chinese or English words in the subagent role text (ChatPane.tsx:898). Fragile; ask the daemon for a flag.
- Injected bot memory is stripped from user messages before display (ChatPane.tsx:886).
- There is no Stop button in ChatPane itself; it is in the session toolbar and the session row menu.
- DeepSeek sessions also show reasoning and tools in the dock's Trajectory tab, +120 per "View earlier activity" (ChatPane.tsx:919-933, 1815; workspace/dock-state.ts:31-33).
- Layout: reading column 840 px, gutter 28-64 px by pane width, composer at most 48% of the pane height (styles.css:1492-1507).

### Dispatch child session dialog — medium

Sources: ChatPane.tsx:149-443, workspace/LaunchModelFields.tsx, model-sources/SourceSelector.tsx
Reached from: "Cross-model child" in the composer options (ChatPane.tsx:1881); "Dispatch workspace session" in the main-bot bar (ChatPane.tsx:1730). Hidden for non-structured sessions (ChatPane.tsx:220)

Actions
- [x] "Target workspace": projects, worktrees and the current folder (ChatPane.tsx:173-180, 274-293) — built (NewSession.swift)
- [x] "Subscription login" / "API model source" (ChatPane.tsx:294-318) — built (Runtime.swift)
- [x] "Child agent runtime": Codex, Claude Code, OpenCode, Pi, Antigravity; DeepSeek only with a subscription (ChatPane.tsx:324-344) — built (NewSession.swift)
- [x] "Subscription account", with "Local OpenCode CLI" for OpenCode (ChatPane.tsx:346-372) — built (Runtime.swift)
- [x] Source and route, or model and effort (ChatPane.tsx:374-401) — built (Runtime.swift)
- [x] "Child task", max 65,536 chars (ChatPane.tsx:403-413) — built (NewSession.swift)
- [x] "Cancel", "Dispatch & open", "Dispatch child" (ChatPane.tsx:427-439) — built (NewSession.swift)

States
- [x] Summary line "Target: folder · model · YOLO auto-approval" (ChatPane.tsx:415-425) — built (NewSession.swift)
- [x] Launch disabled without a task, or without a valid route or account (ChatPane.tsx:214-218); busy blocks closing (ChatPane.tsx:262) — built (NewSession.swift)

API: createCrossModelChild; getLaunchModels and model sources through the shared fields

Non-obvious
- The child is always auto-approve; the dialog says so but offers no choice (ChatPane.tsx:267-270, 423).
- Accounts bound to a model source or an API profile are left out (ChatPane.tsx:154-157). With no other account the dialog starts on model sources (ChatPane.tsx:158).
- `workspace` is sent only when it differs from the current folder (ChatPane.tsx:226).
- Errors appear in the chat pane's error banner behind the open dialog (ChatPane.tsx:250-251).

### Main bot: Model & Harness dialog — medium

Sources: ChatPane.tsx:445-775
Reached from: the bar above an old-style "Prospero Bot" session outside Bots mode (ChatPane.tsx:1713-1740)

Actions
- [-] "Master Session Workspace" (ChatPane.tsx:640-659) — dropped: no main-Bot "Model & Harness" dialog
- [-] "Configuration Source": account or external model source (ChatPane.tsx:660-676) — dropped: no main-Bot "Model & Harness" dialog
- [-] "Harness", "Subscription / Account" (ChatPane.tsx:677-727) — dropped: no main-Bot "Model & Harness" dialog
- [-] Source and route, or model, custom model ID and effort (ChatPane.tsx:728-761) — dropped: no main-Bot "Model & Harness" dialog
- [-] "Cancel", "Apply to Master Session" (ChatPane.tsx:763-771) — dropped: no main-Bot "Model & Harness" dialog

States
- [-] Busy blocks closing (ChatPane.tsx:628); Apply disabled until a workspace and a valid model or account exist (ChatPane.tsx:526-530) — dropped: no main-Bot "Model & Harness" dialog

API: setAgentModel, createSession, renameSession, modelSourceAction `bind`

Non-obvious
- Same agent, account and folder: switches the model in place. Anything else silently creates a new auto-approve session, names it, stores its id and swaps the tab; the old conversation is not carried over (ChatPane.tsx:532-615).
- Fields reset from the session each time it opens (ChatPane.tsx:476-489).
- With `bots.v1` this session is normally replaced by Bots mode, so this dialog and bar may not be worth porting (reachable only for an existing old session; unverified how common).

### Long content and output viewers — small

Sources: TimelineBodyDialog.tsx, ChatPane.tsx:1619-1656, 1883

- [x] Paged viewer for tool output and full text: page number, "Copy page", "Refresh", "Previous page", "Next page", "Close" (TimelineBodyDialog.tsx:40-53) — built (ChatTurn.swift)
- [x] States: loading, "Content may have changed or is temporarily unavailable." + Reload, "Copy failed" (TimelineBodyDialog.tsx:42-44) — built (ChatTurn.swift)
- [x] Simple viewer for subagent details, and tool output on the legacy path: Copy, Close, "Output truncated" at 200,000 characters (ChatPane.tsx:1883) — built (ChatTurn.swift)

API: readTimelineText, getSubagentEvents, getToolOutput (legacy), writeClipboard
Non-obvious: pages carry a generation, so the text cannot change between pages (TimelineBodyDialog.tsx:22, 48-50). Copy covers the current page only. Subagent details are a raw list of event kinds and text, not a rendered timeline (ChatPane.tsx:1645-1649).

### Model switching (ModelSwitcher, ApiModelSourceSwitcher, AgyModelPicker) — medium
Sources: workspace/ModelSwitcher.tsx, workspace/ApiModelSourceSwitcher.tsx, workspace/AgyModelPicker.tsx, workspace/model-catalog.ts
Reached from: ChatPane.tsx:1881; workspace/SessionToolbar.tsx:47 (pty)
Actions:
- [x] Dialog "Model and reasoning effort": search, refresh, pick (list capped at 200), effort incl. "Use model default", Cancel, "Apply to next turn" (workspace/ModelSwitcher.tsx:53, 127-144) — built, a menu instead of a dialog: read again each time it opens, type to find, "Default effort" for each model with efforts
- [x] Agy: cascading menu Model › effort, plus Orchestrator › planner › effort; applies at once (workspace/AgyModelPicker.tsx:280-474, workspace/ModelSwitcher.tsx:99-125) — built, planners in a menu of their own; unverified, needs an Antigravity account
- [-] API profile: dialog "Switch model source / model": source selector, "Execution engine", effort; "Apply to next turn" or "Switch & restart terminal" (workspace/ApiModelSourceSwitcher.tsx:204-274) — dropped: source, model and effort can be chosen; the execution engine is chosen automatically, as decided for the whole app
States:
- [x] Disabled when starting/failed/cancelled/exited/stopped (workspace/ModelSwitcher.tsx:54) — built, also while the agent starts; a stopped session cannot be told apart from one that goes on with the next message
- [x] Loading, no matches, error, saving; dialog cannot close while saving (workspace/ModelSwitcher.tsx:132-138) — built (ChatView.swift)
- [x] API: a busy structured turn blocks switching; a pty may switch but its terminal restarts (workspace/ApiModelSourceSwitcher.tsx:95, 243-246) — built, says so before a menu opens while a turn runs; unverified
API: getAgentModels, setAgentModel, switchAgentModelSource
Non-obvious:
- Engines by protocol: anthropic → claude, pi; openai_responses → codex, pi; chat_completions → pi, agy, plus opencode when not pty (workspace/ApiModelSourceSwitcher.tsx:23-27)
- Dialog text states whether context is kept or handed off (workspace/ApiModelSourceSwitcher.tsx:247-262)
- Catalog cached 60 s, 40 entries (workspace/model-catalog.ts:4-59)

### Launch model fields (shared form block) — small
Sources: workspace/LaunchModelFields.tsx
Reached from: App.tsx:2912, ChatPane.tsx:386 and 740, bots/BotEditorDialog.tsx:737, swarm/AddWorkerDialog.tsx:478, swarm/SwarmRoster.tsx:442, swarm/NewSwarmDialog.tsx:499
Actions:
- [x] Model; Reasoning effort incl. "Use model default"; "Refresh model list" / "Retry loading models" (workspace/LaunchModelFields.tsx:252-352) — built, the list is read again when the form opens; a failed load says why and offers "Try Again"
- [x] "Advanced: Custom model ID (optional override)" with Clear (workspace/LaunchModelFields.tsx:360-396) — built (Runtime.swift)
States:
- [x] Loading; "No models available"; "This model has no selectable effort levels." (workspace/LaunchModelFields.tsx:267-268, 346) — built, "Reading the models…", "This model has none to choose"; the second is unverified
API: getLaunchModels (codex, claude, agy, deepseek, pi only, workspace/LaunchModelFields.tsx:15)
Non-obvious:
- Stale selection falls back in a fixed order (workspace/LaunchModelFields.tsx:18-49)

## 1.4 Project tools and browser

### Files (explorer) — medium
Sources: project-tools/FileExplorer.tsx, project-tools/ProjectToolsPane.tsx, project-tools/ProjectToolsHost.tsx
Reached from: ContextDock Files tab
Actions:
- [x] Header: "Open files (N)", Quick Open, New file, New folder, Refresh project (project-tools/ProjectToolsPane.tsx:119) — built (ToolsPanel.swift)
- [x] Filter field, Esc clears; ↑ ↓ Home End, ←/→ collapse/expand (project-tools/FileExplorer.tsx:43, 59-68) — built (ToolsPanel.swift)
- [x] Row context menu: see section 3 (project-tools/FileExplorer.tsx:46-51) — built (ToolsPanel.swift)
- [x] Create/rename dialog, name max 255 (project-tools/ProjectToolsPane.tsx:129) — built (ToolsPanel.swift)
- [x] "Move to trash" confirmation (project-tools/ProjectToolsPane.tsx:129) — built (ToolsPanel.swift)
States:
- [x] Loading, Retry, "Empty folder", "Showing the first 2,000 entries" (project-tools/FileExplorer.tsx:26-31) — built (ToolsPanel.swift)
API: listProjectFiles, mutateProjectFile (create-file, create-directory, rename, trash, plus save from the editor), writeClipboard
Non-obvious:
- Filter matches loaded entries only; folders always stay visible (project-tools/FileExplorer.tsx:40-41)
- Rename/trash closes affected tabs; a new file opens at once (project-tools/ProjectToolsPane.tsx:95-100)
- Refreshes on activation and window focus; there is no file watcher (project-tools/ProjectToolsPane.tsx:57-62)
- One instance per root, shared by all sessions of that root and never evicted; unsaved buffers survive session switches (project-tools/ProjectToolsHost.tsx:11-34)
- Width ≥620 px shows explorer beside the preview, otherwise one replaces the other (styles.css:63-71)

### Editor, preview and diff — large
Sources: project-tools/FilePreview.tsx, project-tools/MonacoCodeEditor.tsx, project-tools/MonacoDiffView.tsx, project-tools/monaco-setup.ts, project-tools/ProjectFileTabs.tsx
Reached from: file click, search result, Git row, Quick Open, chat file links (chat/MarkdownContent.tsx:229, chat/ConversationTurn.tsx:69)
Actions:
- [x] File tabs: click, middle-click or X to close, reorder; dirty dot; "Staged"/"Diff" tag (project-tools/ProjectFileTabs.tsx:14-18) — built (ToolsPanel.swift)
- [x] Save (button, ⌘S), "Reload file" (disabled while dirty), "Copy contents" (project-tools/FilePreview.tsx:233-244, 319-343) — built (FileView.swift)
- [-] Markdown Editor/Preview toggle; Side-by-side diff; Minimap; Word wrap (project-tools/FilePreview.tsx:262-309) — dropped: no minimap: the panel is a narrow column, and the interface is to be minimal; the scroller, find and Go to Line do its work
- [x] "Back to files/results/changes"; "Toggle file tree" (project-tools/ProjectToolsPane.tsx:125-126) — built (FileView.swift)
- [x] Disk-change banner: "Reload" / "Keep mine" (project-tools/FilePreview.tsx:349-363) — built (FileView.swift)
- [x] "Unsaved changes" dialog on closing, renaming or trashing a dirty file: Cancel / "Discard and continue" (project-tools/ProjectToolsPane.tsx:79-87, 130) — built (FileView.swift)
States:
- [x] Opening, loading editor/diff, image, "Unable to decode this image", "Binary file" (project-tools/FilePreview.tsx:379-430) — built (FileView.swift)
- [x] Over 1 MB: read-only, first 1 MB only (project-tools/FilePreview.tsx:370-374) — built (FileView.swift)
- [x] Footer: Saved / Copied / Unsaved changes, Ln/Col, size, UTF-8 (project-tools/FilePreview.tsx:452-463) — built (FileView.swift)
API: readProjectFile, mutateProjectFile (save), getProjectDiff, getProjectDiffContents, platform
Non-obvious:
- Saving sends the version that was read, so an external change makes the save fail instead of overwriting (project-tools/FilePreview.tsx:211)
- Closing the window or quitting with unsaved files prompts Cancel / Discard (project-tools/ProjectToolsPane.tsx:53-56, main/index.ts:498-502). Easy to lose in native
- Search results open at a highlighted, centred line (project-tools/MonacoCodeEditor.tsx:137-156); markdown then opens in editor mode (project-tools/FilePreview.tsx:70)
- Falls back to a plain unified diff when contents are unavailable or binary (project-tools/FilePreview.tsx:399-419)
- View toggles are component state, not persisted (project-tools/FilePreview.tsx:70-73)
- Monaco supplies highlighting, find/replace, multi-cursor, folding, undo, and TS/JSON/CSS/HTML diagnostics (project-tools/monaco-setup.ts:19-27). None of it exists natively

### Project search — small
Sources: project-tools/SearchPanel.tsx
Reached from: Search tab, ⌘⇧F
Actions:
- [x] Query and path filter; Match case; Whole word (project-tools/SearchPanel.tsx:39-41) — built (ToolsPanel.swift)
- [x] Click a result to open it at its line; results grouped by file — built (ToolsPanel.swift)
States:
- [x] Searching, "N results · N files", error + Retry, "No matches", "Search limit reached. Refine your query or path filter.", skipped count (project-tools/SearchPanel.tsx:43-49) — built, "Try Again" beside the error; unverified
API: searchProject, cancelProjectSearch
Non-obvious:
- 300 ms debounce; a new query cancels the running one (project-tools/SearchPanel.tsx:26-35)
- Field takes focus when the panel activates (project-tools/SearchPanel.tsx:25)

### Git — medium
Sources: project-tools/GitPanel.tsx
Reached from: Git tab
Actions:
- [x] Stage / unstage a file; "Stage all" / "Unstage all" (project-tools/GitPanel.tsx:40-41) — built (ToolsPanel.swift)
- [x] Open a file's staged or working-tree diff (project-tools/GitPanel.tsx:41) — built (ToolsPanel.swift)
- [x] Commit message (max 4000) + "Commit staged changes": needs a message and staged files (project-tools/GitPanel.tsx:49) — built (ToolsPanel.swift)
States:
- [x] Loading, error + Retry, "Commit created", "No staged files", "Working tree clean", "No commits yet", "No Git repository" (project-tools/GitPanel.tsx:42-52) — built (ToolsPanel.swift)
API: getProjectGitStatus, getProjectGitHistory, mutateProjectGit (stage, unstage, commit)
Non-obvious:
- No push, pull, branch switch or discard exists. History rows are not clickable (project-tools/GitPanel.tsx:50)
- A partly staged file appears in both groups (project-tools/GitPanel.tsx:38-39). Renames send both paths (project-tools/GitPanel.tsx:40-41)

### Quick Open — small
Sources: project-tools/QuickOpenDialog.tsx
Reached from: ⌘P, or the header button
Actions:
- [x] Type, ↑ ↓, Enter, click (project-tools/QuickOpenDialog.tsx:92-125) — built (Palette.swift)
States:
- [x] "Indexing project files…", error, "No matching files" (project-tools/QuickOpenDialog.tsx:106-117) — built (Palette.swift)
API: listProjectAllFiles
Non-obvious:
- File list reloads on every open; all words must match; rank is name prefix, name, path; 80 shown (project-tools/QuickOpenDialog.tsx:52-66)
- Enter has no IME guard (project-tools/QuickOpenDialog.tsx:92-99); native should add one

### Project tools: limits the user can hit — small
Sources: main/project-tools.ts, main/fs-ops.ts, main/git-ops.ts, main/rust-runtime.ts, apps/daemon-rs/src/project.rs
Reached from: every project tool
Actions: none
States:
- [x] Only added projects or session folders: "Add this project first" (main/project-tools.ts:43-49) — built (Project.swift)
- [x] Refused paths: .git, absolute, "..", ":" (main/project-tools.ts:30-35); symlinks cannot be changed (main/project-tools.ts:122) — built (Project.swift)
- [x] Rename onto an existing name fails (main/project-tools.ts:134) — built (Project.swift)
- [x] Directory 2,000 entries (main/fs-ops.ts:33); Quick Open 5,000 files (main/project-tools.ts:80); edit/save 1 MB (main/project-tools.ts:138-143) — built (Project.swift)
- [x] Search: 12 s, 10,000 files, 500 matches, files over 1 MB skipped (main/project-tools.ts:166-191) — built (Project.swift)
- [x] Git: root must be the repository root (main/project-tools.ts:221); 30 commits (main/project-tools.ts:233); 500 paths per operation, so "Stage all" fails above that (main/project-tools.ts:306); 30 s and 2 MB output (main/git-ops.ts:19, 83-84) — built (Project.swift)
API: none
Non-obvious:
- Daemon, but only when a session exists for the root: list, read, save, create, rename, search, git status, history, diff, stage, unstage, commit (main/project-tools.ts:50-139, 164, 227-241, 304-311; main/rust-runtime.ts:1139-1198). Search limits are the same there (apps/daemon-rs/src/project.rs:720-760)
- Always Electron code, session or not: Quick Open file list (main/project-tools.ts:56-101), side-by-side diff contents (main/project-tools.ts:263-296), trash via shell.trashItem (main/index.ts:947), and the repository-root check (main/project-tools.ts:218-221)
- So native must build those four, and all of the operations for projects that have no session, or the daemon must gain endpoints
- Stage/unstage is refused if the file's status changed since the last refresh (main/project-tools.ts:308-310)

### Built-in browser — large
Sources: browser/BuiltInBrowserPane.tsx, main/browser-manager.ts, main/browser-cdp.ts
Reached from: Browser tab, ⌘⇧B, agent reveal
Actions:
- [x] Tabs: click, middle-click or X to close, New tab; no reorder (browser/BuiltInBrowserPane.tsx:188-239)
- [x] Back, Forward, Reload/Stop; address + Enter (browser/BuiltInBrowserPane.tsx:248-297)
- [x] "Dev": lets agents run scripts on localhost without asking (browser/BuiltInBrowserPane.tsx:300-313)
- [-] Console/Network drawer with error badge, Clear, Close: replaced by Web Inspector; agents still read both (browser/BuiltInBrowserPane.tsx:314-324, 494-568) — dropped: replaced by Web Inspector, as the item says
- [x] DevTools "DT"; "Open in system browser" (browser/BuiltInBrowserPane.tsx:325-348)
- [x] Quick links localhost:3000 / 5173 / 8080 (browser/BuiltInBrowserPane.tsx:30-34, 475-484) — built, on an empty page; unverified
- [x] Approval banner: "Allow once", "Trust host" (hidden for eval), "Deny" (browser/BuiltInBrowserPane.tsx:361-409)
- [x] Takeover banner: reason, optional note, "Done, continue" (browser/BuiltInBrowserPane.tsx:411-439) — built, unverified
States:
- [x] Empty; "Agent controlling browser: action"; error with "Close tab" or dismiss (browser/BuiltInBrowserPane.tsx:352-355, 441-486) — built, "Agent · clicking" with the target in the tooltip; "Close Tab" beside an error; unverified
- [x] Unanswered approval is denied after 60 s; takeover fails after 5 min (main/browser-manager.ts:34-35, 730-737, 1092-1099)
API: browser.getState/setBounds/newTab/selectTab/closeTab/navigate/back/forward/reload/stop/setDevMode/toggleDevTools/getConsole/getNetwork/clearTelemetry/resolveApproval(allow_once|allow_host|deny)/resolveHumanTakeover/subscribeState/subscribeReveal, openExternal
Non-obvious:
- Approval rule: localhost is free; other hosts prompt unless trusted; eval prompts unless Dev mode is on and the page is localhost (main/browser-cdp.ts:113-127). Only open/navigate, new tab, click, type, press, select and eval ask; reading the page (snapshot, screenshot), scroll, history, wait and tab switching never do, on any site (main/browser-manager.ts:845-1069). Trusted hosts last until quit (main/browser-manager.ts:60)
- One approval and one takeover at a time; agent actions run one by one (main/browser-manager.ts:709-710, 778-792, 1074-1075)
- 12 tabs, oldest evicted (main/browser-manager.ts:186-189). Popups become tabs (main/browser-manager.ts:220-228). Only http/https (main/browser-manager.ts:230-239)
- Page permissions denied except clipboard write and fullscreen (main/browser-manager.ts:178-181)
- Console/Network keep 200 entries per tab (main/browser-manager.ts:33)
- Cookies persist in partition persist:prospero-browser (main/browser-manager.ts:31); tabs do not. Moving logins to WKWebView: unverified
- Agents reach it through a bridge file used by MCP/CLI (main/index.ts:168-173); this must keep working
- Built on CDP. WKWebView has no CDP, so accessibility snapshots, network log, eval, key/mouse input and DevTools need another design, or a bundled Chromium

## 1.5 Agents: accounts and usage

### Accounts & model sources page (shell + Subscriptions tab) — medium
Sources: accounts/AccountsPane.tsx, accounts/use-account-actions.ts, accounts/account-request-state.ts, accounts/accounts.css, account-profile-form.ts, account-usage-cache.ts
Reached from: view "providers" (App.tsx:4298-4299); also New Session dialog's configure-accounts action, which stashes the session draft first (App.tsx:4387-4391)
Actions:
- [x] Two-way switch "Subscriptions (N)" / "API model sources" (accounts/AccountsPane.tsx:49-56); always opens on Subscriptions (accounts/AccountsPane.tsx:22) — built (Page.swift, Accounts.swift)
- [x] Filter pills: "All subscriptions (N)", "Codex (N)", "Claude (N)", "Antigravity (N)" (accounts/AccountsPane.tsx:65-77) — built (Accounts.swift)
- [x] Toggle "Legacy API profiles (N)", only if any exist; off by default; adds legacy API profile cards to the grid (accounts/AccountsPane.tsx:78-82,30) — built (Sources.swift)
- [x] "Refresh" / "Updating": forces list + usage reload; disabled while loading/busy (accounts/AccountsPane.tsx:85-87) — built (Accounts.swift)
- [x] "Add subscription": scrolls to the create form and focuses its first enabled input (accounts/AccountsPane.tsx:88-90) — built (Accounts.swift)
- [x] Legacy banner "Detected N legacy API profile(s). Third-party APIs are now managed under API model sources." + "Go to API model sources" (accounts/AccountsPane.tsx:93-98) — built (Accounts.swift)
- [x] Inline refresh error "Retry" (accounts/AccountsPane.tsx:58) — built (Accounts.swift)
- [x] Section headings "Official CLI subscription sign-ins" + count, "Add subscription sign-in" (accounts/AccountsPane.tsx:101,113) — built (Accounts.swift)
States:
- [x] Empty: "No subscription accounts match. Create an isolated CLI subscription on the right or switch to API model sources." (accounts/AccountsPane.tsx:110) — built (Accounts.swift)
- [x] Daemon offline: refresh error "Start the local service to manage accounts."; all mutating buttons disabled (accounts/use-account-actions.ts:27-31,66-69; accounts/AccountsPane.tsx:38) — built, rows are disabled too while the service is away; "Try Again" beside the error; unverified
- [x] Success notice auto-clears after 4 s (accounts/use-account-actions.ts:59-63) — built (Accounts.swift)
- [x] List failure "Unable to read the account list. Retry." (accounts/use-account-actions.ts:45) — built (Accounts.swift)
- [x] Buttons disabled globally while any action is busy, list is loading, or a dialog is open (accounts/AccountsPane.tsx:38) — built (Accounts.swift)
API: accountAction{type:"agent.accounts.list"}, getUsage (via cache), listSessions{ids:[id],limit:1}; accounts themselves come from snapshot.accounts (main stores the response, main/index.ts:1842)
Non-obvious:
- Accounts carrying `modelSource` are hidden here entirely; "legacy" = has apiProfile or apiProfileError (accounts/AccountsPane.tsx:27-29)
- Engine grouping uses accountEngine: explicit engine, then pi/agy, then chat-completions profile => opencode, else agent (shared/account-capabilities.ts:15-21)
- Usage matched by accountId, falling back to an account-less entry for the same agent (accounts/AccountsPane.tsx:104)
- Feature gates by daemon capability: agent.api-protocols.v1, agent.api-validation.v1, agent.api-engine-validation.v1, agent.account.api.models, agent.account.config (account-profile-form.ts:22-31,126-128; accounts/AccountsPane.tsx:33-37)
- Generation counter + alive flag; usage failure is deliberately silent and never blocks the list (accounts/use-account-actions.ts:32-41); starting an action invalidates an in-flight list load (accounts/use-account-actions.ts:70-74); after an action a background refresh runs without the spinner (accounts/use-account-actions.ts:78)
- One action at a time in UI (busyRef), and main serialises all account mutations in one queue (accounts/use-account-actions.ts:65; main/index.ts:1828)
- Layout: 1fr + 310px form column, single column when narrow (styles.css:275,311,314); card grid min 260px (styles.css:308)

### Account card — medium
Sources: accounts/AccountCard.tsx, accounts/ApiValidationDetails.tsx, accounts/UsageMeters.tsx
Reached from: accounts/AccountsPane.tsx:105
Actions:
- [x] "Test connection" (API account + validation capability; disabled if profile error or signed_out) (accounts/AccountCard.tsx:42) — built (Sources.swift)
- [x] "Validate Agent" (engine validation capability; same disabling) (accounts/AccountCard.tsx:43) — built (Sources.swift)
- [x] "Set default" (when not default) (accounts/AccountCard.tsx:44) — built (Accounts.swift)
- [x] "Edit" (managed only) (accounts/AccountCard.tsx:45) — built (Accounts.swift)
- [x] "Advanced" (managed, or ids native-claude / native-codex; needs config capability; not model-source accounts) (accounts/AccountCard.tsx:46) — built (Accounts.swift)
- [x] "Sign in" / "Sign out" (managed, non-API). NO confirmation for sign out (accounts/AccountCard.tsx:47) — built (Accounts.swift)
- [x] "Delete" (managed; disabled while activeSessions > 0). Native confirm in main, Chinese only: 删除 Agent 账号, cancel is default (accounts/AccountCard.tsx:48; main/index.ts:1835-1839) — built (Accounts.swift)
States:
- [x] Header: engine logo, name, protocol label or "agent · status", "N sessions", "Default" pill (accounts/AccountCard.tsx:31-33) — built, the logo stands at the head of the agent's group
- [x] Per-card inline error by key prefix id: (accounts/AccountsPane.tsx:106; accounts/AccountCard.tsx:50); spinner on the pending test button only (accounts/AccountCard.tsx:28,42-43) — built, unverified
- [-] Model-source line "source · route · vN · Historical binding" (accounts/AccountCard.tsx:36) — unreachable today because the pane filters modelSource accounts out (accounts/AccountsPane.tsx:27) — dropped: unreachable in the old app too, as the item says
- [x] API status texts: "Profile needs repair", "API key missing", "Runtime unavailable", "API checks passed", "API checks failed", "Configured · unverified" (account-profile-form.ts:62-70) — built, "no key", "agent not installed", "not tested", "test passed", "test failed". "Needs repair" cannot occur: the daemon sends no apiProfileError
- [x] Validation block: "API protocol", "Runtime", "Streaming", "Tool calls" each "Passed"/"Failed"/"Not tested" + detail + timestamp (accounts/ApiValidationDetails.tsx:13-21) — built, under the row of an older profile once it was tested; providers.py
- [x] Engine block: "Agent execution passed"/"Agent execution failed"/"Agent execution unverified"; "Runtime", "Configuration", "Streaming", "Tool execution"; engine + CLI version + time + detail (accounts/ApiValidationDetails.tsx:23-30; account-profile-form.ts:37-42) — built, same place, with agent, version and time; providers.py
- [-] "Model capability support": per declared capability "Applied to local configuration" / "Saved, but not applied by this engine" / "Enforcement not reported" (accounts/ApiValidationDetails.tsx:31-34); labels "Context window","Maximum output","Tool calls","Image input","Reasoning" (account-profile-form.ts:54-60) — dropped: capability application is not shown, by decision
- [x] Cost warnings: "Both checks send small real requests and may use credits. …" or "Testing sends small requests to the configured service and may use credits. …" (accounts/ApiValidationDetails.tsx:35-37) — built (Sources.swift)
API: accountAction types agent.account.default, agent.account.login (cols 120, rows 40), agent.account.logout, agent.account.delete, agent.account.api.test (scope "engine" optional) (accounts/use-account-actions.ts:9,98-102)
Non-obvious:
- Login returns a sessionId: a provisional shell session "<name> · 登录" is opened at once, then replaced by the real record from listSessions (accounts/use-account-actions.ts:87-94; account-profile-form.ts:207-227). Title suffix is Chinese in both languages.
- A failed validation is a completed action (notice with detail), not an error (accounts/use-account-actions.ts:104-109); notices "Validation completed" / "Account action completed"
- "No sign-in session was returned. Retry sign-in." when login gives no session (accounts/use-account-actions.ts:107)
- Test timeouts: 45 s protocol, 90 s engine (main/index.ts:1841)

### Usage / quota surfaces (getUsage) — small
Sources: accounts/UsageMeters.tsx, account-usage-cache.ts, App.tsx (DaemonAgentsCard), workspace/ContextDock.tsx
Reached from: three places plus a prefetch:
- [x] 1. Account cards (accounts/AccountCard.tsx:39): "Lifetime tokens", "Credits" ("Unlimited"), latest daily bucket (accounts/UsageMeters.tsx:8-9); per window: label, "N% available", bar, "<time> reset" (accounts/UsageMeters.tsx:9-13); "Spend limit used / limit" meter (accounts/UsageMeters.tsx:13) — built, unverified (needs a real account)
- [-] 2. Hover card on the sidebar footer "Daemon" item: "Online agents", "N active sessions", per-agent session count, first window (or spend) "% available", progress bar (App.tsx:686-759,2204-2232). Delay 180 ms, close 160 ms (App.tsx:2206-2207) — dropped: no usage card on hover
- [x] 3. Context dock "Execution" tab, Tokens row = input + output tokens of the session via getUsage(session.id) (workspace/ContextDock.tsx:46-51,86) — built (DetailsView.swift)
- [x] Prefetch when daemon is running and the set of account id:status changes (App.tsx:3489-3491,3605-3607) — built, five seconds after the start, and whenever the state of an account changes; unverified
States:
- [x] "Usage appears after the account signs in"; "Usage is unavailable for this account" or server reason; "The account is connected, but no plan rate-limit windows were returned." (accounts/UsageMeters.tsx:6-7,13) — built, the reason is said in the row; a failed read says so; for a signed-out account the row says "Not signed in" beside "Sign In"; unverified
- [x] agy: "Uses local Antigravity subscription quota"; API accounts: "API usage is managed by the provider" (accounts/AccountCard.tsx:39) — built, agy says whose quota it uses; API connections are not among the accounts, by decision
- [-] Hover card: "Daemon is offline", "Loading usage…", "Usage unavailable", "No agents are online.", "Start the daemon to see agents and usage here." (App.tsx:703-705,729-733,749-755) — dropped: no usage card on hover
API: getUsage() (global), getUsage(sessionId)
Non-obvious:
- Windows report utilization; UI shows REMAINING = max(0, round(100 - utilization)) (accounts/UsageMeters.tsx:11)
- 60 s freshness, single in-flight promise shared by all callers, persisted to localStorage so numbers show immediately on launch (account-usage-cache.ts:3-4,27-53)
- Hover-card picks the first AVAILABLE usage entry for the agent, else any (App.tsx:711)
- usage:get rejects ids that are not structured sessions in the snapshot, so the dock shows an error/"Unavailable" for PTY sessions (main/index.ts:1507-1514)
- The daemon item click: running => Settings view, offline => startDaemon (App.tsx:2212-2216)
- costUsd / subscription fields exist in the type but are not rendered in this area (shared/types.ts:390-391)

### Create subscription form — small
Sources: accounts/AccountCreateForm.tsx, accounts/account-request-state.ts
Reached from: accounts/AccountsPane.tsx:114
Actions:
- [x] "CLI agent" select: Codex (ChatGPT Plus / Pro / Team), Claude (Claude Pro / Max / Team). No Antigravity option (accounts/AccountCreateForm.tsx:43) — built (Accounts.swift)
- [x] "Display name", required, max 80, placeholder "Work account" (accounts/AccountCreateForm.tsx:44) — built (Accounts.swift)
- [x] Submit (button or Enter) "Create and sign in" / "Working…" (accounts/AccountCreateForm.tsx:41,48-50) — built (Accounts.swift)
States:
- [x] Help "Create an isolated account and open the official CLI sign-in terminal." (accounts/AccountCreateForm.tsx:45); error block receives focus (accounts/AccountCreateForm.tsx:30,47) — built (Accounts.swift)
- [x] Partial success: "The account was created, but sign-in did not start. Retry sign-in from this account."; "The account was created but was missing from the result. Refresh the list to sign in."; "Isolated CLI account created"; "Account created. Continue signing in from its card." (accounts/use-account-actions.ts:117-122); failure "Unable to create the account. Retry." (accounts/use-account-actions.ts:123) — built (Accounts.swift)
API: accountAction agent.account.create then agent.account.login (accounts/account-request-state.ts:86,92)
Non-obvious:
- Two-step flow; new account identified by accountId, else last name+agent match not in the pre-existing id set (accounts/account-request-state.ts:81-100; account-profile-form.ts:147-159)
- Name cleared only on success (accounts/AccountCreateForm.tsx:36)

### Edit account dialog — medium
Sources: accounts/AccountEditDialog.tsx, accounts/account-form-actions.ts, account-profile-form.ts
Reached from: "Edit" on a managed card (accounts/AccountsPane.tsx:121)
Actions:
- [x] "Display name" max 80, autofocus (accounts/AccountEditDialog.tsx:90) — built, providers.py
- [x] API profiles only: "API protocol" select (needs protocols capability; disabled if locked or only one protocol for the agent) with engine hint (accounts/AccountEditDialog.tsx:92-96) — built, unverified in this build
- [x] "Base URL" max 2000; "API Key" password, max 8192, placeholder "Leave empty to keep the current credential" or "Re-enter when changing the connection" (accounts/AccountEditDialog.tsx:97-98) — built (Sources.swift)
- [x] Model catalog picker; model capability fields (accounts/AccountEditDialog.tsx:99-101) — built, "Read Models" fills a menu; the abilities are the same fields as those of a source's model; unverified in this build
- [x] "Cancel", "Save"/"Saving…"; Save needs name, and URL+model when an unlocked API profile, and the key on old daemons if the connection changed (accounts/AccountEditDialog.tsx:107-110) — built (Sources.swift)
States:
- [x] Descriptions by case: "Change the display name of this isolated CLI account." / "This is a pinned model-source binding. Only its account alias can be changed here." / "Only the display name can be changed while sessions are active." / "Leave API Key empty to retain the saved credential." / "The older daemon requires the API Key again when changing connection settings." (accounts/AccountEditDialog.tsx:81-85) — built (Sources.swift)
- [x] "The saved profile could not be read. Re-enter the service URL and model."; "End active sessions before changing the connection or model."; "Edit the connection or model in the source on this page. New sessions use the new version."; "Re-enter the API Key to save connection changes."; "The connection has changed. Save before fetching models, or enter a new API key to test this draft."; "Unable to update account" (accounts/AccountEditDialog.tsx:60,87,100,102,106) — built (Sources.swift)
API: accountAction agent.account.rename, agent.account.api.configure (accounts/account-form-actions.ts:41-58)
Non-obvious:
- Closes silently: unlike the other editors there is NO discard prompt (accounts/AccountEditDialog.tsx:71)
- Connection locked if model-source bound or activeSessions > 0 (account-profile-form.ts:130-133)
- Changing protocol resets URL/model/key/capabilities to defaults: codex gpt-5 or gpt-4.1 at https://api.openai.com/v1, claude claude-sonnet-4-5 at https://api.anthropic.com (accounts/AccountEditDialog.tsx:72-75; account-profile-form.ts:161-174)
- Protocols per agent: claude=[anthropic]; opencode/agy=[chat]; pi=all; else responses+chat (account-profile-form.ts:180-185)
- Old daemon path may send two sequential actions (configure, rename) (accounts/account-form-actions.ts:55-58)
- Unknown capability fields from newer daemons are preserved on save (account-profile-form.ts:91-93)

### Model catalog picker — medium
Sources: accounts/ModelCatalogPicker.tsx, accounts/feature-errors.ts
Reached from: accounts/AccountEditDialog.tsx:99 (only user)
Actions:
- [x] Free-text "Model" max 300 (accounts/ModelCatalogPicker.tsx:73-75) — built (Sources.swift)
- [x] "Fetch models" / "Refresh" / "Loading" (accounts/ModelCatalogPicker.tsx:76-79); "Toggle model catalog" chevron (accounts/ModelCatalogPicker.tsx:80) — built (Sources.swift)
- [x] "Search models" / "Search name or model ID", max 200 (accounts/ModelCatalogPicker.tsx:89) — built (Sources.swift)
- [x] Listbox "Provider model catalog"; click picks, closes and refocuses the text field (accounts/ModelCatalogPicker.tsx:90-92); arrows/Home/End with wraparound, Esc closes only the list (accounts/ModelCatalogPicker.tsx:85-88,93-99) — built, for older profiles a menu, which has these keys by itself; for sources the checkboxes
- [x] "Show more" +100 (accounts/ModelCatalogPicker.tsx:105) — built (Sources.swift)
States:
- [x] "This daemon cannot fetch model catalogs. Enter a model manually."; "Enter a service URL and API key to fetch the catalog."; "No models were returned. You can still enter a model ID."; "Unable to fetch the catalog. Retry or enter a model manually."; "No matches. You can enter a custom model ID."; "N models" (accounts/ModelCatalogPicker.tsx:64,66,82-83,103,105) — built (Sources.swift)
- [x] 15 mapped error codes + default with optional line/column: authentication, unsupported, network, timeout, invalid_format, empty_catalog, limit_exceeded, invalid_request, not_found, forbidden, conflict, syntax, invalid_config, storage, busy (accounts/feature-errors.ts:4-22) — built, with line and column
API: getAccountModels({accountId}) or ({protocol, baseUrl, apiKey}) — exactly one form allowed (shared/account-features.ts:13-16)
Non-obvious:
- Any change of account/protocol/URL/key discards catalog and in-flight result (accounts/ModelCatalogPicker.tsx:31-44)
- Request uses the draft only if key+URL are typed; uses the saved account only if protocol and URL are unchanged; else fetching is disabled (accounts/account-form-actions.ts:15-21)
- Search matches id, label, owner, description; deferred (accounts/ModelCatalogPicker.tsx:34,45-47). Main timeout 35 s (main/index.ts:1620)

### Advanced configuration dialog — large
Sources: accounts/AdvancedConfigEditor.tsx, accounts/account-request-state.ts
Reached from: "Advanced" on a card (accounts/AccountsPane.tsx:122)
Actions:
- [x] "Configuration document" select (label · FORMAT); disabled while busy or dirty (accounts/AdvancedConfigEditor.tsx:151-156) — built (Accounts.swift)
- [x] "Default model" (only if editableKeys has default_model) (accounts/AdvancedConfigEditor.tsx:158-170) — built (Accounts.swift)
- [x] "Default reasoning effort": "Use model default" + supportedEfforts; stale value shown disabled "No longer supported" (accounts/AdvancedConfigEditor.tsx:171-179) — built (Accounts.swift)
- [x] "Independent Proxy URL", "NO_PROXY", "Custom Environment Variables (KEY=VALUE)" (only if editableKeys has proxy_url) (accounts/AdvancedConfigEditor.tsx:180-192) — built (Accounts.swift)
- [x] Disclosure "Edit configuration source · FORMAT": raw text, max 16384, lists "Editable fields: …" and "Managed by Prospero" (accounts/AdvancedConfigEditor.tsx:193-197) — built (Accounts.swift)
- [x] "Save configuration"/"Saving…"; "Close" (accounts/AdvancedConfigEditor.tsx:204) — built (Accounts.swift)
- [x] Error row "Reload" or "Reload and discard draft" (accounts/AdvancedConfigEditor.tsx:202) — built, "Load Them and Drop My Changes" after a conflict; providers.py
- [x] "Discard unsaved changes?" dialog: "Keep editing" / "Discard" or "Reload" (accounts/AdvancedConfigEditor.tsx:207) — built (Accounts.swift)
States:
- [x] "Loading configuration…", "This account does not expose any configuration documents.", "This document is a read-only preview.", "Configuration saved for new sessions." (accounts/AdvancedConfigEditor.tsx:148,150,198,203) — built (Accounts.swift)
- [x] "The saved effort is no longer supported by this model. …" blocks save; "No effort options are declared for this model or engine. …" (accounts/AdvancedConfigEditor.tsx:177-178) — built, unverified
- [x] "Saved settings apply only to new sessions; existing sessions keep their configuration. Active sessions: N." (accounts/AdvancedConfigEditor.tsx:200) — built (Accounts.swift)
- [x] Discard texts "The draft will be replaced after the latest configuration loads successfully." / "The saved account configuration will stay unchanged." (accounts/AdvancedConfigEditor.tsx:207) — built (Accounts.swift)
API: getAccountConfig(accountId), setAccountConfig({accountId, documentId, revision, content?, defaultModel?, defaultEffort?, proxyUrl?, noProxy?, env?})
Non-obvious:
- Only changed fields are sent; empty = null = clear (accounts/AdvancedConfigEditor.tsx:117-125)
- Revision conflict sets `conflicted`, which disables Save until reload (accounts/AdvancedConfigEditor.tsx:95,127-130)
- Env parser: blank and # lines skipped, name regex, bilingual line-number errors, sorted output (accounts/account-request-state.ts:31-57)
- Closing during load is allowed (cancels), during save is not (accounts/AdvancedConfigEditor.tsx:139-143); responses for another account are rejected (accounts/AdvancedConfigEditor.tsx:74-76)
- The two failure strings from hooks "Configuration unavailable" are never shown verbatim: they are mapped by code

## 1.6 Agents: API model sources

### API model sources pane — large
Sources: model-sources/ModelSourcesPane.tsx, model-sources/use-model-sources.ts, model-sources/source-requests.ts, model-sources/source-state.ts, model-sources/model-sources.css
Reached from: accounts/AccountsPane.tsx:60-61
Actions:
- [x] Header "Refresh"; "Organize profiles" (only if unmigrated API profiles exist); "Add model source" (model-sources/ModelSourcesPane.tsx:134) — built, "Refresh" beside "Add Source"; providers.py
- [x] Source list search "Filter model sources"/"Search sources" over name + base URLs, max 200; rows show "N models · N keys", "Disabled" (model-sources/ModelSourcesPane.tsx:140) — built, the search appears from seven sources on; unverified
- [x] "Edit connection"; "Disable new sessions"/"Enable"; "Delete model source" => confirm "Delete model source?" (model-sources/ModelSourcesPane.tsx:141) — built (Sources.swift)
- [x] "Shared credentials": "Add credential" (max 32); "Edit / rotate"; remove (disabled while a route uses it) => confirm "Remove this credential?" (model-sources/ModelSourcesPane.tsx:143-144) — built (Sources.swift)
- [x] "Models & agents": "Add model manually" (needs a credential; max 500 routes) (model-sources/ModelSourcesPane.tsx:145) — built (Sources.swift)
- [x] "Filter configured models"/"Search model name or ID" over name + model (model-sources/ModelSourcesPane.tsx:132,146) — built (Sources.swift)
- [x] Per route: "Default" label or "Set default"; "New session" (needs source+route enabled and tools not false); "Edit"; "Disable"/"Enable"; remove => confirm "Remove model route?" (model-sources/ModelSourcesPane.tsx:147) — built (Sources.swift)
- [x] "Show more models" +50 (model-sources/ModelSourcesPane.tsx:149) — built (Sources.swift)
- [x] Disclosure "Session account bindings (N)": name, vN, "Current version"/"Historical version"; "Restore independent profiles" => confirm "Restore independent profiles?" (model-sources/ModelSourcesPane.tsx:151) — built, "Connections of sessions (N)", folded; unverified
- [x] Generic confirm dialog "Cancel"/"Confirm", stays open with error on failure (model-sources/ModelSourcesPane.tsx:158) — built (Sources.swift)
- [x] Error banner "Refresh and retry" (model-sources/ModelSourcesPane.tsx:136) — built, "Try Again" in the error; unverified
States:
- [x] Unsupported/offline: "Start or update the local daemon to manage shared sources. CLI accounts and legacy profiles are retained." (model-sources/ModelSourcesPane.tsx:135) — built (Sources.swift)
- [x] "Loading model sources…"; empty "Configure a service address once, then add or enable multiple models. …"; "No matching models. Add one manually or enable one from the catalog."; "Saved. Existing sessions keep their original connection version." (model-sources/ModelSourcesPane.tsx:120,138-139,148) — built, "Reading the model sources…"; unverified
- [x] Phases disabled/loading_initial/ready/revalidating/stale_error/failed: cached sources stay usable on error (model-sources/use-model-sources.ts:14-57) — built (Sources.swift)
API: modelSourceAction kinds list, models, create, update, delete, credential.set, credential.remove, routes.set, route.remove, migration.preview, migration.apply, migration.rollback; bind is used at session creation (App.tsx:2645); subscribeModelSources
Non-obvious:
- Every mutation carries the source `revision` (optimistic concurrency); stale revision fails server-side
- "Connection version N"; sessions are pinned to the version they were created with
- Refresh on window focus in background + push updates (model-sources/use-model-sources.ts:85-92)
- Request coalescing for list/models only, max 32 tracked; any mutation clears it (model-sources/source-requests.ts:4-21)
- "New session" jumps to New Session with the source preselected (App.tsx:4299)
- Closing any editor refreshes the list (model-sources/ModelSourcesPane.tsx:128). Timeout 45 s (main/index.ts:1631)
- Responsive: list 170-240px left; stacked under 800px with list max 180px (model-sources/model-sources.css:6,62-63)

### Provider catalog section (inside source detail) — medium
Sources: model-sources/ModelSourcesPane.tsx (SourceCatalog)
Reached from: model-sources/ModelSourcesPane.tsx:150 (disclosure "Read the provider model catalog", collapsed)
Actions:
- [x] "Catalog protocol", "Catalog credential" selects ("Add a credential first" when none) (model-sources/ModelSourcesPane.tsx:60-61) — built (Sources.swift)
- [x] "Fetch models"; "Sync and enable all models" (forces upstream refresh, then enables all) (model-sources/ModelSourcesPane.tsx:62-63,50-57) — built (Sources.swift)
- [x] "Filter catalog"/"Filter model ID or name"; checkbox per model (already enabled = checked+disabled, "Enabled"); "Show more models" +100; "Enable selected models (N)" (model-sources/ModelSourcesPane.tsx:67-73) — built (Sources.swift)
States:
- [x] >500 models: "The catalog exceeds 500 models. Filter and enable a smaller selection." (model-sources/ModelSourcesPane.tsx:53); selection capped at 500 (model-sources/ModelSourcesPane.tsx:70) — built, says that a source holds at most 500 models once that many are chosen; unverified
- [x] "Some models report only one token limit. Chat Completions requires both, …"; "No matching models. You can add one manually."; "Showing N of M" (model-sources/ModelSourcesPane.tsx:66,71-72) — built, unverified
API: modelSourceAction models (refresh?), routes.set
Non-obvious:
- Existing routes are only re-enabled, never overwritten; new names truncated to 80 (model-sources/source-state.ts:93-99)
- Any source revision/protocol/credential change clears the catalog and the selection (model-sources/ModelSourcesPane.tsx:35)

### Organize existing API profiles (migration) dialog — small
Sources: model-sources/ModelSourcesPane.tsx (MigrationDialog)
Reached from: "Organize profiles" after migration.preview (model-sources/ModelSourcesPane.tsx:118,157)
Actions:
- [x] Per group (protocol + base URL): "N profiles · N distinct credentials", names; "Migration destination" = "Create a new source" or "Merge into X" (disabled if X has a different URL for that protocol); "Migrated source name" max 80; "Confirm migration of this group" (model-sources/ModelSourcesPane.tsx:84-89); "Close" (model-sources/ModelSourcesPane.tsx:93) — built (Sources.swift)
States:
- [x] "No valid profiles remain to migrate."; "Skipped N profiles with unavailable credentials or grouping limits."; error in dialog (model-sources/ModelSourcesPane.tsx:83,91-92) — built (Sources.swift)
API: modelSourceAction migration.preview / migration.apply{migrationId,name,target?}
Non-obvious: migrated groups disappear one by one; dialog stays open (model-sources/ModelSourcesPane.tsx:121)

### Add / Edit model source dialog (with onboarding) — large
Sources: model-sources/SourceDialogs.tsx (EditorFrame, SourceConnectionDialog), model-sources/SourceOnboardingModels.tsx
Reached from: model-sources/ModelSourcesPane.tsx:154
Actions:
- [x] "Name" max 80; per endpoint "Protocol" (no duplicates; locked if a route uses it), "Base URL" max 2000, "Remove protocol endpoint", "Custom headers (optional)" one Header: Value per line max 65536; "Add protocol endpoint" (max 3) (model-sources/SourceDialogs.tsx:72-81) — built (Sources.swift)
- [-] Create only: "Credential name" (default "Default key"), "API Key" max 8192 (model-sources/SourceDialogs.tsx:83) — dropped: the first key is called "Default" and is renamed with its pencil; asking for the name of an only key is one field too many
- [x] Onboarding: "Model discovery protocol" (if >1), "Connect and load models"/"Loading models…"/"Refresh models" (model-sources/SourceOnboardingModels.tsx:67-68); "Search discovered models"/"Search model ID or name" (model-sources/SourceOnboardingModels.tsx:72); checkboxes with "Context"/"Output limit"/"Unknown" (model-sources/SourceOnboardingModels.tsx:73-78); "Manual model ID"/"Enter a model ID manually" + "Add model", Enter adds (model-sources/SourceOnboardingModels.tsx:81) — built, providers.py (typed model ID); both limits in the tag of a model
- [-] "Selected models and parameters" select (first = "Default"), "Make default model", "Deselect", "Display name", capability fields, "Default reasoning effort" (model-sources/SourceOnboardingModels.tsx:82-90) — dropped: chosen models are not edited one by one
- [x] "Cancel"/"Save"; dirty close => "Discard unsaved changes?" "Keep editing"/"Discard changes"; error row "Close and reload" (model-sources/SourceDialogs.tsx:42-45) — built (Sources.swift)
States:
- [x] "Selected N / 100"; "Loaded N models; showing the first 100. Search to narrow the results."; "No matches. You can add a model manually."; "Unable to load models. Retry or add a model manually."; "The catalog reported only one token limit: …"; "No models selected. You can also save the connection and add models later." (model-sources/SourceOnboardingModels.tsx:51,65,78-79,87,91) — built, unverified
- [x] Header errors: Use Header: Value on each line / Duplicate header names / Invalid or reserved headers (model-sources/source-state.ts:9-19) — built (Sources.swift)
API: modelSourceAction create{operationId,…,routes} / update{revision,…}; getAccountModels({protocol,baseUrl,apiKey,headers?})
Non-obvious:
- operationId is generated once per dialog, so a retried create is idempotent (model-sources/SourceDialogs.tsx:69)
- Editing key or headers clears selected models; editing an endpoint keeps only drafts whose normalised URL+headers are unchanged (model-sources/SourceDialogs.tsx:65-68,79,83; model-sources/source-state.ts:76-83)
- Save blocked while discovery is running (model-sources/SourceDialogs.tsx:71)
- Editor save errors are caught locally; form submit stops propagation because dialogs nest (model-sources/SourceDialogs.tsx:40)

### Credential dialog — small
Sources: model-sources/SourceDialogs.tsx (SourceCredentialDialog)
Reached from: model-sources/ModelSourcesPane.tsx:155 and "+ Add key" in the source selector (model-sources/SourceSelector.tsx:95)
Actions:
- [x] "Add API key · <source>" / "Edit or rotate credential": "Credential name" max 80, "API Key" or "New API key (leave empty to retain)" max 8192 (model-sources/SourceDialogs.tsx:92-94) — built (Sources.swift)
States:
- [x] "Saved keys are never displayed. New sessions use the rotated key; existing sessions keep their original credential." (model-sources/SourceDialogs.tsx:95); same frame (discard/errors) as above — built, Cancel asks when something was typed; providers.py
API: modelSourceAction credential.set

### Model route dialog — small
Sources: model-sources/SourceDialogs.tsx (SourceRouteDialog)
Reached from: model-sources/ModelSourcesPane.tsx:156
Actions:
- [x] "Add model route"/"Edit model route": "Display name" 80, "Upstream model ID" 300, "Protocol / agent engine", "Default credential", capabilities, "Default reasoning effort" ("Default / no override", undeclared value shown "declare support first") (model-sources/SourceDialogs.tsx:109,116-122) — built (Sources.swift)
States:
- [x] "Declare this reasoning effort in model capabilities first." (model-sources/SourceDialogs.tsx:112) — built (Sources.swift)
API: modelSourceAction routes.set (single route)
Non-obvious: effort is hidden and never sent for Chat Completions; changing protocol resets it (model-sources/SourceDialogs.tsx:114,118,122)

### Model capability fields (shared) — small
Sources: ModelCapabilitiesFields.tsx, account-profile-form.ts
Reached from: accounts/AccountEditDialog.tsx:101, model-sources/SourceOnboardingModels.tsx:88, model-sources/SourceDialogs.tsx:121
Actions:
- [x] Disclosure "Model capabilities (optional)" (open by default): "Context window (tokens)", "Maximum output (tokens)"; "Tool calls", "Image input", "Reasoning" = "Unknown"/"Supported"/"Unsupported"; "Supported reasoning efforts" comma list max 160 (ModelCapabilitiesFields.tsx:17-38) — built (Sources.swift)
States:
- [x] "Chat Completions requires both token limits or neither."; "Agents require tool calls; this setting disables session launch."; "The current OpenCode engine does not apply reasoning effort settings." (ModelCapabilitiesFields.tsx:21,32,37) — built (Sources.swift)
Non-obvious (validation at save, bilingual errors): integers 1..100,000,000; both-or-neither for chat; output <= context; effort whitelist, anthropic narrower; non-reasoning model cannot declare efforts (account-profile-form.ts:92-124). Accepts Chinese comma and spaces as separators (account-profile-form.ts:114)

### Source selector (shared picker) — medium
Sources: model-sources/SourceSelector.tsx, model-sources/source-state.ts
Reached from: New Session (App.tsx:2869), chat child-dispatch and cross-model dialogs (ChatPane.tsx:375,729), Bot editor (bots/BotEditorDialog.tsx:724), Add worker (swarm/AddWorkerDialog.tsx:465), New swarm (swarm/NewSwarmDialog.tsx:486), in-session switcher (workspace/ApiModelSourceSwitcher.tsx:214)
Actions:
- [x] "Model source" + "Refresh sources"; "Model"; "Credential (API key)" (shown if allowAddKey or >1 key; "Use model default · X", "(route default)"); "+ Add key" (only New Session passes allowAddKey; max 32); "Reasoning effort" ("Route default (x)" / "Use model default") (model-sources/SourceSelector.tsx:33-93) — built, keys are added under "Set Up Sources…", which keeps the form; read again each time the form opens; the default effort is named (Runtime.swift)
- [x] "Use updated configuration" when the source revision moved (model-sources/SourceSelector.tsx:106) — built, the form always uses the source as it is now; a conflict loads the new one and says so (Providers.swift)
States:
- [x] "Loading…", "Choose source", "Choose enabled model", " (disabled)"; summary "Protocol: · Model: · Context: · Key: · effort"; "The source changed. Confirm before using its new configuration."; "Add a source and enable models on the Accounts & model sources page." (model-sources/SourceSelector.tsx:39-40,51,104,106-107) — built, (Runtime.swift)
API: none directly (parents pass sources); credential.set through the nested dialog
Non-obvious:
- Auto-selects when no value: remembered source/route, else source default route, else first; ignores disabled or tools=false routes (model-sources/SourceSelector.tsx:20-25; model-sources/source-state.ts:36-58)
- Agent/protocol compatibility: pi=any, claude=anthropic, opencode/agy=chat, others=non-anthropic (model-sources/source-state.ts:21-26)
- A selection with a stale revision counts as NO selection, so launch is blocked until confirmed (model-sources/source-state.ts:33)
- After adding a key it is selected automatically if exactly one new credential appears (model-sources/SourceSelector.tsx:95-101)

## 1.7 Settings, mobile pairing, diagnostics, skills

### Settings — large
Sources: settings/SettingsPane.tsx, settings/SettingRow.tsx, settings/SettingsNav.tsx, settings/settings-state.ts, settings/settings.css, shared/desktop-settings.ts
Reached from: view "settings" (App.tsx:4305); see navigation context
Five vertical tabs: "General", "Appearance", "Terminal", "Runtime and network", "Relay" (settings/settings-state.ts:1-7). Always opens on General (settings/SettingsPane.tsx:25).
"desktop.json" below = DesktopSettings, saved by StateStore in the Rust data home's desktop folder (main/index.ts:140; main/state-store.ts:447), seeded once from the legacy ~/.prospero/desktop.json (main/index.ts:93-104).

| Tab | Label (id) | Control | Default | Persisted | Cite |
|---|---|---|---|---|---|
| General | "Start local service" (startDaemonOnLaunch) | switch | on | desktop.json | settings/SettingsPane.tsx:151; main/state-store.ts:244 |
| General | "Keep running in background" (minimizeToTray) | switch | on | desktop.json | settings/SettingsPane.tsx:152; main/state-store.ts:247 |
| General | "Launch at sign-in" (launchAtLogin) | switch | off | desktop.json + macOS login item | settings/SettingsPane.tsx:153; main/index.ts:1900 |
| General | "Interface language" | select 中文 / English | zh | localStorage prospero.language | settings/SettingsPane.tsx:154-159; locale.tsx:46-53 |
| Appearance | "Theme" (theme) | select "System"/"Light"/"Dark" | system | desktop.json | settings/SettingsPane.tsx:162-164; main/state-store.ts:249 |
| Appearance | "Optical tint" | select "Crystal"/"Mist Indigo"/"Warm Quartz" | crystal | localStorage prospero.appearance.tint | settings/SettingsPane.tsx:165-171; design-system/appearance.ts:18-26 |
| Appearance | "Liquid Glass surfaces" | switch glass/solid | on (glass) | localStorage prospero.appearance.material | settings/SettingsPane.tsx:172-174; design-system/appearance.ts:28-36 |
| Appearance | "Interface font" (uiFontFamily) | text, saves on Enter/blur, placeholder "System default" | empty | desktop.json (key removed when empty) | settings/SettingsPane.tsx:175-177; main/state-store.ts:1181-1185 |
| Appearance | "Conversation text size" | slider 13-24 step 1 + value + "Reset" | 16 | localStorage prospero.conversationFontSize | settings/SettingsPane.tsx:178-184; chat/display.ts:4-9 |
| Terminal | "Monospaced font" (terminalFontFamily) | text max 200, not empty | Cascadia Mono, Consolas, SFMono-Regular, Menlo, monospace | desktop.json | settings/SettingsPane.tsx:192-194; shared/terminal-typography.ts:24 |
| Terminal | "Font size" (terminalFontSize) | number, integer 8-48 | 14 | desktop.json | settings/SettingsPane.tsx:195-197; shared/terminal-typography.ts:25 |
| Runtime | "Daemon backend" (daemonBackend) | select Rust / "Legacy (deprecated / unavailable)" | current backend | desktop.json + runtime-switch file; relaunches the app | settings/SettingsPane.tsx:201-211; main/index.ts:232-243 |
| Runtime | "Listening interface" (daemonBind) | select "All interfaces" + IPv4 interfaces + refresh | 0.0.0.0 | desktop.json | settings/SettingsPane.tsx:229-232; main/state-store.ts:253 |
| Runtime | "Full access" (fullAccessPermission) | switch | off | desktop.json. Windows-only, drop | settings/SettingsPane.tsx:233-235; shared/desktop-settings.ts:34-38 |
| Relay | "WSS URL" | url text, max 2000, applied by Enable | daemon value | daemon (CLI), not DesktopSettings | settings/SettingsPane.tsx:243-245; main/index.ts:1880 |

Settings with NO row in this pane:
- [x] workspaceSort recent|name, default recent: set only in the sidebar workspace menu "Sort by" "Recent"/"Name" (App.tsx:2022-2043; main/state-store.ts:250). It also sorts remote workspaces (App.tsx:2173). Every other SETTING_KEYS entry (shared/desktop-settings.ts:3-15) has a row. — built (Sidebar.swift)
- [x] Sidebar width/open, focus mode, shell mode, dock layout etc. are localStorage preferences owned by other sections. — built (Preferences.swift)

Actions (non-setting controls):
- [x] Runtime summary chips: "Selected", "Default", "Rust binary" "Found"/"Missing", daemon version + 12-char build id, "A daemon update is pending until active sessions finish", "Last rollback" (settings/SettingsPane.tsx:212-220) — built, a lasting note on the Service page when another version runs (unverified); there is no rollback any more
- [x] Daemon: status dot, PID + 127.0.0.1:port, "Start"/"Starting…", "Restart", "Stop" (Stop only for a managed daemon; none asks for confirmation) (settings/SettingsPane.tsx:221-228) — built, "Process" on the Service page
- [-] "Refresh interfaces" (settings/SettingsPane.tsx:231) — dropped: listening on a network card is not offered
- [x] Relay "Connection status" + "Refresh relay status"; "Relay service" "Enable"/"Disable" (no confirmation); "Rotate key" => native confirm in main, Chinese only (settings/SettingsPane.tsx:239-252; main/index.ts:1875-1878) — built (Mobile.swift)
- [x] Per-row "Retry" after an error (settings/SettingRow.tsx:26) — built, at the only row that can fail (Open at login), beside what macOS says; unverified
- [x] Live previews: conversation text (two sample lines), terminal sample using the font/size drafts (settings/SettingsPane.tsx:185-188,198) — built, a sample in the terminal's font and size
States:
- [-] Row feedback "Working…" / "Saved" / error; saved text disappears after 2.5 s, errors persist (settings/SettingRow.tsx:23-27; settings/settings-state.ts:55-62) — dropped: a change takes effect at once and can be seen; a mark for it would only add noise. Errors are said and stay
- [x] Results: "Reset to system default", "Font family cannot be empty", "Font size must be an integer from 8 to 48", "Daemon started"/"Daemon restarted"/"Daemon stopped", "Status updated", "Relay enabled"/"Relay disabled"/"Relay key rotated", "Enter a valid wss:// relay URL without credentials or a fragment" (settings/SettingsPane.tsx:94,101,112,122,133-140) — built (Settings.swift)
- [x] Relay states "Disabled","Connected","Connecting","Connection error","Waiting to connect" (settings/SettingsPane.tsx:15-21) — built (Mobile.swift)
- [-] Backend select disabled if forced by PROSPERO_BACKEND, with explanatory text (settings/SettingsPane.tsx:201-202) — dropped: backend selection
API: updateSettings(patch), listNetworkInterfaces, startDaemon/restartDaemon/stopDaemon, relayAction status|enable{url?}|disable|rotate-key
Non-obvious:
- FINDING: "Listening interface" has no effect on the Rust backend. The UI value goes to desktop.json only; daemonBind is consumed only by the legacy runtime (main/daemon-runtime.ts:90-91) and a status printout (main/index.ts:1958). Electron spawns "serve --data-dir … --remote-ws" (main/rust-process.ts:185), and that command takes its remote listen address from `bind` in the daemon's own config (apps/daemon-rs/src/main.rs lines 1464-1471), which no desktop main code writes (grep). So the row's "Applies when the daemon next starts." is untrue: a user who restricts the interface still listens on whatever that config says (all interfaces when unset). Native must write the daemon config or drop the row.
- FINDING: legacyAvailable is hard-coded false (main/index.ts:226), so the backend select cannot switch; treat as "obsolete in native"
- Saves are serialised per group ("settings", "runtime", "relay") and de-duplicated per row; retry reruns the same operation (settings/settings-state.ts:37-75)
- Dirty text fields are not overwritten by incoming snapshots (settings/SettingsPane.tsx:58-70)
- Terminal fields save on blur; Enter blurs, guarded for IME composition (settings/SettingsPane.tsx:193,196). Interface font saves on Enter WITHOUT an IME guard (settings/SettingsPane.tsx:176)
- Interfaces load lazily on first opening Runtime (settings/SettingsPane.tsx:82-84); a saved address that no longer exists stays selectable (settings/SettingsPane.tsx:230); only external IPv4 (main/index.ts:1305)
- relay actions run the daemon binary as a CLI child process and parse --json (main/index.ts:1873-1886; main/rust-runtime.ts:2000-2013)
- Font strings are sanitised, CJK fallbacks appended (shared/terminal-typography.ts:82-119); interface font is applied as CSS --ui-font (App.tsx:3597-3604)
- launchAtLogin passes --background (hidden start); the stored value is never reconciled with System Settings (no getLoginItemSettings in main)
- Keep-in-background: closing the window hides it; when off, closing quits (main/index.ts:527-543)
- Nav collapses to a horizontal strip under 850px, arrow keys follow (settings/SettingsNav.tsx:11-19; settings/settings.css:71-76)

### Mobile (paired devices) — medium
Sources: ManagementPanes.tsx (DevicesPane)
Reached from: view "mobile" (App.tsx:4283-4284)
Actions:
- [x] Device list: name, "Paired"/"Awaiting first connection", last seen or "Never connected", tags "Shell"/"Read only", "Orchestration", "Relay" (ManagementPanes.tsx:109-126) — built (Mobile.swift)
- [x] Revoke (trash icon) => native confirm in main, Chinese only 撤销设备 (ManagementPanes.tsx:127-136; main/index.ts:1863-1864) — built (Mobile.swift)
- [x] Pair form: "Device name" max 80 (default "My phone"), "Allow Shell / Agent sessions" (default on; turning off also clears orchestration), "Allow task creation and worker dispatch" (default on, needs shell), "Generate QR code"/"Generating" (ManagementPanes.tsx:186-221) — built (Mobile.swift)
- [x] Result: QR image, "Copy pairing code"/"Copying", "Back" (returns focus to name) (ManagementPanes.tsx:152-183) — built (Mobile.swift)
States:
- [x] "No devices are paired yet."; "The pairing data contains access credentials. Do not share it."; "Pairing QR code generated"; "Pairing code copied"; "Revoked “X”"; "The QR code is unavailable. Copy the pairing code and enter it manually." with "QR code generation failed. You can still copy the pairing code: …"; "No valid pairing code was generated"; "Copy failed"; "Unable to revoke device" (ManagementPanes.tsx:40-47,64-65,82-83,142,164,167) — built (Mobile.swift)
API: pairDevice({name,allowShell,allowOrchestration}) => {output,uri}; revokeDevice(id,name); writeClipboard
Non-obvious:
- QR generated client-side, 280px, margin 1, fixed dark-on-white colours regardless of theme (ManagementPanes.tsx:38,42)
- Device list refreshes from the snapshot; the pairing result is lost when leaving the view
- Main substitutes "Windows device" for an empty name (main/index.ts:1847-1848)

### Diagnostics (logs) — small
Sources: ManagementPanes.tsx (LogsPane)
Reached from: view "diagnostics" (App.tsx:4302-4303)
Actions:
- [x] "Clear"/"Clearing"; disabled when empty; native confirm in main, Chinese only 清空诊断日志 (ManagementPanes.tsx:247-265; main/index.ts:1912-1917) — built (Service.swift)
- [x] Select/copy text in the log view (plain preformatted text, ManagementPanes.tsx:268) — built (Service.swift)
States:
- [x] Runtime header "Rust backend" or "Local daemon"; check chips "Rust HTTP","Structured sessions","PTY terminal","Windows ConPTY","Session Host","Relay host" ok/missing (ManagementPanes.tsx:239-246,265-267) — built (Service.swift)
- [x] "No logs yet. Runtime details will appear here after the daemon starts."; "Diagnostic logs cleared"; "Logs could not be cleared" (ManagementPanes.tsx:256-257,268) — built (Service.swift)
API: clearLogs; logs text arrives in snapshot.logs
Non-obvious:
- Keeps last 500 lines / 500,000 chars, flushed every 120 ms to desktop.log, secrets redacted by regex before storing (main/state-store.ts:36-37,1203-1221)
- No filter, search, autoscroll or export exists
- ConPTY and Session Host chips are hard-wired true off Windows. Windows-only, drop (ManagementPanes.tsx:243-244)

### Skills — medium
Sources: SkillsPane.tsx
Reached from: view "skills" (App.tsx:4300-4301)
Actions:
- [x] "Choose workspace" select (aliases respected) (SkillsPane.tsx:154-157,16-20); "Search skills" max 500, over name+description+path+scope (SkillsPane.tsx:127-131,158-161); "Refresh" (SkillsPane.tsx:146-149) — built (Skills.swift)
- [x] Row "Show SKILL.md"/"Revealing…" reveals in Finder (SkillsPane.tsx:186-189) — built (Skills.swift)
- [x] "Show N more", 60 per page (SkillsPane.tsx:14,193); "Add workspace"/"Opening…" when there are no projects (SkillsPane.tsx:202) — built (Skills.swift)
States:
- [x] "Local runtime is offline"/"Start the daemon to scan skills."; "Unable to load skills"; "Unable to complete action"; "Action complete" + "Revealed X in the file manager"; "Scanning skill directories…"; "No skills found"/"No matching skills"; "This skill has no description."; count badge "N skills" (SkillsPane.tsx:88,162,165-172,184,199-200) — built (Skills.swift)
API: listSkills(cwd), revealSkill(path,cwd), chooseProject
Non-obvious:
- Generation tokens drop stale lists on workspace switch; reload when daemon starts (SkillsPane.tsx:45-74,115-125)
- Read-only: no install/edit/toggle. Main re-lists skills to verify a path before revealing (main/index.ts:1149-1157)

## 1.8 Remote computers and workspaces

### Remote computers — large
Sources: RemoteHostsPane.tsx, main/remote-host-store.ts, main/remote-shell-manager.ts, main/remote-shell-client.ts
Reached from: view "remote" (App.tsx:4281-4282); "Pair a remote computer" in the workspace picker (App.tsx:4384)
Actions:
- [x] Disclosure "Add remote computer" (open when no hosts): masked "Remote computer pairing code" max 65536, "Import computer", Enter submits (RemoteHostsPane.tsx:84-91) — built (Computers.swift)
- [x] Host card: name, addresses, "Relay available"/"Relay connection"; "Connect Shell" or "Sessions"; remove icon with NO confirmation, and it also deletes that host's remote workspaces (RemoteHostsPane.tsx:93-97; main/index.ts:1014-1020) — built (Computers.swift)
- [x] Toolbar: status, "New Shell directory (optional)" max 4096, "+ Shell", "Refresh sessions", "Disconnect" (RemoteHostsPane.tsx:99-105) — built (Computers.swift)
- [x] Session tabs, terminal, "Ctrl+C", "End current Shell" (no confirmation) (RemoteHostsPane.tsx:106-108) — built (Sidebar.swift)
States:
- [x] "Connecting…","Connected","Connected via relay","Direct connection","Disconnected","Reconnecting (n)" (RemoteHostsPane.tsx:30-34,62,68) — built (Computers.swift)
- [x] Inline error (RemoteHostsPane.tsx:92) — built (Computers.swift)
API: listRemoteHosts, importRemoteHost, removeRemoteHost, connectRemoteHost, disconnectRemoteHost, listRemoteShells, createRemoteShell, killRemoteShell, subscribeRemoteShell
Non-obvious:
- Connecting auto-selects the first shell or creates one (RemoteHostsPane.tsx:69-70); re-clicking a connected host only refreshes the list
- Ended sessions vanish on done/died/completed only; list capped at 128 (RemoteHostsPane.tsx:40-42). Another pane uses a wider ended set (remote-workspaces/remote-workspace-state.ts:19-21)
- Leaving the page unmounts the terminal but the connection stays open in main; on return nothing is selected
- Pairing records hold tokens and client keys, encrypted with Electron safeStorage; never sent to the renderer (main/remote-host-store.ts:12,104-113)
- Client races all LAN addresses and relay in parallel, 6 s timeout (main/remote-shell-client.ts:75-88,139); ping after 10 s idle, drop after 15 s, checked every 5 s (main/remote-shell-client.ts:221-228); reconnect 250/500/1000/2000/5000 ms then every 5 s, resuming from the last sequence (main/remote-shell-manager.ts:37,319-323,342-353)
- Shell creation timeout 15 s leaves an "uncertain create" that blocks another create in that folder until the session list is refreshed, to avoid duplicates (main/remote-shell-manager.ts:88-110,292-306); directory read timeout 10 s (main/remote-shell-manager.ts:134-138)

### Workspace picker (New Session dialog, "workspace" tab) — medium
Sources: remote-workspaces/AddWorkspaceDialog.tsx (WorkspacePicker), remote-workspaces/workspace-location.ts, remote-workspaces/workspace-picker.css
Reached from: New Session dialog workspace tab (App.tsx:2988-2992). The AddWorkspaceDialog wrapper has no importer (see section 7)
Actions:
- [x] Radio "This computer (default)" / "Remote computer", arrow keys/Home/End (remote-workspaces/AddWorkspaceDialog.tsx:104-112) — built, one list with a heading for other computers (NewSession.swift)
- [x] Local: "Choose local folder" => native folder panel (remote-workspaces/AddWorkspaceDialog.tsx:134,87-89; main/index.ts:1073-1078) — built (NewSession.swift)
- [x] Remote: "Paired computer" select + "Refresh remote computers"; "Pair a remote computer" when none (remote-workspaces/AddWorkspaceDialog.tsx:114-120) — built (Computers.swift)
- [x] Browse: "Up","Home","Computer" (if supportsRoots); "Filter folders" max 200; click folder to descend; "Add current remote folder"; "Cancel" (remote-workspaces/AddWorkspaceDialog.tsx:122-126,134) — built, unverified
States:
- [x] "Use a local folder and this computer’s agent environment."; "Loading…"; "No paired computers"; "Reading remote folders…"; "No matching subfolders. You can select the current folder."; "Showing 200 of N folders; type a name to filter."; "Remote files are not mounted or copied locally. …"; error + "Retry" (remote-workspaces/AddWorkspaceDialog.tsx:113,116,123-133) — built (Computers.swift)
API: listRemoteHosts, listRemoteDirectories({hostId,path,root}), addRemoteWorkspace, chooseProject
Non-obvious:
- Directories only, first 200 rendered (remote-workspaces/AddWorkspaceDialog.tsx:102,126); stale listings dropped by generation and by echoed host/path/root (remote-workspaces/AddWorkspaceDialog.tsx:57-73)
- Paths are always relative to a root (home | computer | X:); drive roots are for Windows REMOTE hosts, so keep them (remote-workspaces/workspace-location.ts:5-15; shared/remote-workspaces.ts:40-51)

### Remote workspaces in the sidebar — small
Sources: remote-workspaces/RemoteWorkspaceList.tsx, remote-workspaces/use-remote-workspaces.ts
Reached from: sidebar list below local projects (App.tsx:2173)
Actions:
- [x] Click opens; context menu (see section 3); "Show more remote workspaces" +40 (remote-workspaces/RemoteWorkspaceList.tsx:44-56) — built (Sidebar.swift)
- [x] "Rename remote workspace" dialog, max 80, Enter saves (IME-guarded); "Remove remote workspace" dialog, "Remove shortcut" (remote-workspaces/RemoteWorkspaceList.tsx:57-63) — built, both places ask first; remote.py presses the one on the Computers page, the sidebar's is the same
States:
- [x] "Only remove the shortcut from this computer. Remote files and sessions are not affected." (remote-workspaces/RemoteWorkspaceList.tsx:58); load error + "Retry remote workspaces" (App.tsx:2174) — built, in that question; remote.py
API: listRemoteWorkspaces, renameRemoteWorkspace, forgetRemoteWorkspace, subscribeRemoteWorkspaces
Non-obvious:
- Uses the sidebar search query over name/host/path and workspaceSort; recent = lastOpenedAt ?? createdAt (remote-workspaces/RemoteWorkspaceList.tsx:30)
- Reloads on window focus and on every view change; pushes win over in-flight reads (remote-workspaces/use-remote-workspaces.ts:23-35)
- Limit 200, id = hash of host + normalised cwd (main/remote-workspaces.ts:8,16-19)

### Remote workspace pane — large
Sources: remote-workspaces/RemoteWorkspacePane.tsx, remote-workspaces/remote-workspace-state.ts, remote-workspaces/remote-workspaces.css
Reached from: view workspaces with an active remote workspace (App.tsx:4297); restored on launch from localStorage (App.tsx:3277-3301)
Actions:
- [x] Shell tabs (arrows/Home/End select), "New remote Shell", "Refresh remote sessions", "Enter focus mode"/"Exit focus mode" (remote-workspaces/RemoteWorkspacePane.tsx:116-135) — built (Sidebar.swift)
- [x] Status bar "Reconnect"/"Connecting…"; empty state "Open Shell" (remote-workspaces/RemoteWorkspacePane.tsx:136-143) — built (PaneHost.swift)
States:
- [x] "Connecting to the remote computer…","Relay connection","Direct connection","Reconnecting…","Disconnected; remote processes are retained","Remote connection failed. Retry.","The remote workspace changed. Open it again.","Update the desktop client to open remote workspaces.","Opening remote workspace…","No Shell is open in this workspace" (remote-workspaces/RemoteWorkspacePane.tsx:56,82-90,138,143) — built (PaneHost.swift)
- [x] App-level "Restoring remote workspace…" + "Retry" while the list is not ready (App.tsx:4297) — built (PaneHost.swift)
API: openRemoteWorkspace(id,{newSession}), listRemoteWorkspaceShells(id), subscribeRemoteShell
Non-obvious:
- Opening a workspace automatically attaches the remembered shell, else the newest, else creates one (remote-workspaces/RemoteWorkspacePane.tsx:46-71; main/remote-workspaces.ts:162-172)
- Only PTY shells whose normalised cwd equals the workspace folder, newest first (remote-workspaces/remote-workspace-state.ts:27-34)
- One open job per workspace, shared across remounts (remote-workspaces/remote-workspace-state.ts:7-17)
- There is no close/kill button for a shell here, only on Remote computers
- Toolbar is a window drag region in CSS; tabs scroll with a hidden scrollbar (remote-workspaces/remote-workspaces.css:2-9)

### Remote terminal — large
Sources: remote-workspaces/RemoteTerminal.tsx, remote-workspaces/remote-terminal-state.ts, terminal-clipboard.ts
Reached from: RemoteHostsPane.tsx:107, remote-workspaces/RemoteWorkspacePane.tsx:142
Actions:
- [x] Type, IME text and binary input (remote-workspaces/RemoteTerminal.tsx:129-137); copy/paste/select-all keys (section 3); paste file => shell-escaped paths (terminal-clipboard.ts:36-44) — built (TerminalView.swift)
- [x] Click links (OSC 8 and detected URLs) => openExternal, with javascript/data/vbscript blocked (remote-workspaces/RemoteTerminal.tsx:21-27,58,64; shared/external-url.ts:3-19) — built (Ghostty.swift)
- [x] Right click: selects word, native Copy/Paste menu (remote-workspaces/RemoteTerminal.tsx:57,192-196); Option-drag forces selection — built, unverified
- [x] "Retry" on error (remote-workspaces/RemoteTerminal.tsx:190) — built (PaneHost.swift)
States:
- [x] "Restoring remote terminal…"; "Terminal restoration timed out. Retry the connection." after 12 s; "The remote terminal is not ready; connect before pasting"; "This remote terminal accepts text; upload the image to the remote host and paste its remote path"; "Upload the image to the remote host, then paste its remote path" (remote-workspaces/RemoteTerminal.tsx:91-94,139-142,189) — built (PaneHost.swift)
API: attachRemoteShell, detachRemoteShell, sendRemoteShellInput, resizeRemoteShell, subscribeRemoteShell, openTerminalContextMenu, writeClipboard, openExternal
Non-obvious:
- This is xterm.js, NOT Ghostty: scrollback 3000, 120x36 initial, bar cursor, blink off with reduced motion (remote-workspaces/RemoteTerminal.tsx:53-59). Native needs a Ghostty surface fed from a remote byte stream
- Sequence protocol: snapshot then strictly +1 output; a gap or >2 MiB backlog discards the queue and requests a new snapshot; snapshot max 8 MiB, dims <= 1000 (remote-workspaces/remote-terminal-state.ts:21-47)
- Input is disabled until attached, connected and no snapshot is pending; sends are strictly ordered (remote-workspaces/RemoteTerminal.tsx:73-74,129-134); max 350,000 base64 chars per send (main/index.ts:1058)
- Resize debounced 100 ms, refit after a snapshot (remote-workspaces/RemoteTerminal.tsx:76-84,104-108); allowed 2-500 x 2-300 (main/index.ts:1062)
- Ownership: newest attached view controls input; others get "Another view controls this terminal" (main/remote-shell-manager.ts:145-174,207-210)
- Theme colours derive from app tokens and update live (remote-workspaces/remote-terminal-state.ts:75-100; remote-workspaces/RemoteTerminal.tsx:153-162)

## 1.9 Bots mode

### Bot roster (sidebar) — small
Sources: bots/BotRoster.tsx, bots/bot-helpers.ts, bots/bots.css; host App.tsx:1744-1772
Reached from: App.tsx:1764 when shell mode is "bots" (switch "Workspaces" / "Bots", App.tsx:1709-1742)
Actions:
- [x] Search field "Search bots": matches name, model, agent, description, case-insensitive (bots/BotRoster.tsx:26, :33) — built (Sidebar.swift)
- [x] Escape in search clears it (bots/BotRoster.tsx:34) — built (Sidebar.swift)
- [x] Click a bot row: select it (bots/BotRoster.tsx:61). Resolves to its last chosen thread this run, else primary, else first (App.tsx:3848-3856) — built (Sidebar.swift)
- [x] "+" "New Sub-Bot" on the Team group header (bots/BotRoster.tsx:45) — built (Sidebar.swift)
- [x] "Create first Sub-Bot" row when there are no sub-bots (bots/BotRoster.tsx:90-94) — built (Sidebar.swift)
- [x] Row "..." menu: "New chat", "Configure Bot" (bots/BotRoster.tsx:83-84) — built (Sidebar.swift)
- [-] Host: "+" in the sidebar header is "New thread" in bots mode (App.tsx:1669-1698) — dropped: the mode switch became a section of the sidebar
- [x] Host: "Daemon offline · Reconnect" row starts the daemon; disabled and "Connecting…" while starting (App.tsx:1746-1763) — built (Sidebar.swift)
States:
- [x] Search without a match: "No bots found"; empty groups are hidden while searching (bots/BotRoster.tsx:37, :40) — built, Bots are found by the sidebar's search (Sidebar.swift)
- [x] Row: avatar, name, Feishu state dot if Feishu enabled, then unread pill OR relative time of the newest thread (bots/BotRoster.tsx:63-71) — built, time of the newest thread; Feishu's state is in the tooltip (Sidebar.swift)
- [x] Second line: "Main chat", else chat name / reminder title / thread title / description / agent (bots/BotRoster.tsx:55-56) — built, in the tooltip, rows have one line (Sidebar.swift)
- [x] Tooltip "name · agent · model" (bots/BotRoster.tsx:60) — built (Sidebar.swift)
API: none directly. Host: startDaemon; botAction `thread.create` (App.tsx:3880)
Non-obvious (would be lost in a rewrite):
- Two fixed groups in order: "Personal" (master), "Team" (sub). No sorting inside a group; daemon order is kept (bots/BotRoster.tsx:38-39)
- Row menu shows on hover/focus; the time label hides then and the text gets 18px right padding (bots/bots.css:116-117)
- Icon-collapsed sidebar hides search and text, leaves the avatar (bots/bots.css:115)
- Row highlight only when the app view is "workspaces" (App.tsx:1766)
- Selected bot and per-bot thread are memory only; restart returns to "master" (App.tsx:3708-3709)

### Bots mode pane (shell, header, side panel, banners, hero) — large
Sources: bots/BotsModePane.tsx, bots/use-bots.ts, bots/bots.css
Reached from: App.tsx:4287 (lazy) when view is "workspaces" and shell mode is "bots"
Actions:
- [x] Header "New chat" icon: only on the chat tab with the side panel closed; disabled + spinner while creating (bots/BotsModePane.tsx:359-364) — built (BotView.swift)
- [x] Header "Settings": opens the bot editor at Identity & Persona (bots/BotsModePane.tsx:365; App.tsx:4432) — built (BotView.swift)
- [x] Header "Chats and tasks sidebar" toggle, chat tab only (bots/BotsModePane.tsx:368-375) — built, "Show or Hide the List", kept between launches; bots.py
- [x] "Chat" back button on Tasks / Memory / Skills tabs (bots/BotsModePane.tsx:429-433) — built (BotView.swift)
- [x] Side panel "Routines" heading opens Tasks; each of up to 3 routine rows opens Tasks focused on that task (bots/BotsModePane.tsx:390-401) — built, "Next Tasks" under the list; the task is marked on the page; unverified
- [x] Side panel footer "Memory" (with count) and "Skills" open those tabs (bots/BotsModePane.tsx:380-385) — built, the count stands beside "Notes" in Memory
- [x] Proactive banner: "View reminder" if its thread exists and is not the active one, otherwise "View Tasks"; plus "Got it" (ack) (bots/BotsModePane.tsx:484-498) — built (BotView.swift)
- [x] "Remembered:" banner: "View" opens Memory, "Undo" deletes the item, no confirmation (bots/BotsModePane.tsx:511-522) — built (BotView.swift)
- [-] Hero composer: 3-line text field, "Start chat" (needs non-blank text), Enter sends, Shift+Enter newline (bots/BotsModePane.tsx:572-602) — dropped: no hero for an empty chat
- [-] Hero: 3 starter prompt cards that send immediately; separate sets for master/sub and zh/en (bots/BotsModePane.tsx:40-62, :607-619) — dropped: no hero for an empty chat
- [x] No-bot screen: "Create Sub-Bot" (bots/BotsModePane.tsx:258) — built (Sidebar.swift)
States:
- [-] No bot: "Welcome to Prospero Bot Mode" / "Connecting to local daemon…" (bots/BotsModePane.tsx:242-264) — dropped: cannot occur: the service always makes the first Bot, and an unreachable service is said in the sidebar; the Bots section, with "New Bot", stays even when it is empty
- [x] Daemon offline or without "bots.v1": on first load the same "Connecting…" screen, with no hint to update the daemon; after a good load the old bots stay on screen (App.tsx:3722-3725; bots/use-bots.ts:33-34, :65) — built, "Bots could not be loaded" (Sidebar.swift)
- [-] Hero when the bot has no active thread; description fallback "Always-on personal agent…"; inline error (bots/BotsModePane.tsx:549-568) — dropped: no hero for an empty chat
- [x] Proactive banner when unreadProactiveCount > 0 and a latest notice exists (bots/BotsModePane.tsx:474) — built (BotView.swift)
- [x] "Remembered:" banner only if the newest memory event is "added", not reverted and at most 10 min old (bots/BotsModePane.tsx:235-240) — built (BotView.swift)
- [-] Lazy-load fallback: spinner + "Loading…" (App.tsx:4277) — dropped: obsolete, nothing is loaded lazily
API: botAction `thread.ensure_primary`, `thread.mark_read`, `thread.create`, `thread.dispatch`, `notices.ack`, `memory.item.delete` (bots/BotsModePane.tsx:139, :162, :283, :276, :306, :321); listSessions({ids, limit:1}) (:185); botWork `submit` (:289). Catalog hook: botAction `list`, subscribeBots (bots/use-bots.ts:79, :103)
Non-obvious (would be lost in a rewrite):
- Four tabs: chat, tasks, memory, capabilities. Changing bot resets to chat (bots/BotsModePane.tsx:117-119). On the chat tab the header is drawn inside ChatPane's toolbar, not here (:427, :539-540)
- Opening a bot without a thread silently calls `thread.ensure_primary`, once per bot; cleared on failure/cancel so it can retry (bots/BotsModePane.tsx:133-156)
- Unread threads are marked read only while the chat tab is visible (bots/BotsModePane.tsx:159-170)
- Missing session: looked up by ID, meanwhile a stand-in idle session is built from bot settings (bots/BotsModePane.tsx:177-214)
- If ChatPane reports the session missing, the thread is archived automatically, no prompt (bots/BotsModePane.tsx:544-546). Trigger seen in ChatPane's non-paged poll (ChatPane.tsx:1482); paged path unverified
- Hero send differs: master creates a thread, then submits a botWork job; sub-bot uses `thread.dispatch` (bots/BotsModePane.tsx:273-289)
- Existing bug: new-chat errors are stored in heroError, which only the hero shows. With a chat open, failure is invisible (bots/BotsModePane.tsx:295, :564)
- `notices.ack` and "Undo" failures have no catch, so no message (bots/BotsModePane.tsx:301-329)
- Pane width <= 700px: side panel becomes an overlay (max 310px, 55px from top, shadow), default closed, remembered separately from wide mode, closes when a thread is picked (bots/BotsModePane.tsx:88-92, :97, :417; bots/bots.css:1641-1651). Wide default is open
- Wide side panel is on the RIGHT (row-reverse), width clamp(228px, 22% of pane, 286px) (bots/bots.css:297, :317)
- 60s clock tick re-renders the whole pane: it expires the memory banner and also keeps relative times fresh in the routines, chat list and Tasks tab (bots/BotsModePane.tsx:127-130)
- Routines: enabled tasks, soonest first, unscheduled last (bots/BotsModePane.tsx:332-333)
- Thread crumb hides when the conversation is <= 610px wide (bots/bots.css:927-928)
- Speaker name map from recent Feishu senders, overridden by admin names (bots/BotsModePane.tsx:222-233)
- Catalog: generation counter drops stale replies; old bots stay visible during refetch or error (bots/use-bots.ts:67-92). App.tsx uses only `bots` and `applyBots`: phase, loading, error and refresh are never read, so a failed first load looks like "Connecting…" forever
- Refetch triggers: window focus, and a signature of id:status for up to 60 sessions already known as bot threads (bots/use-bots.ts:108-122; App.tsx:3727-3735)
- Host shows new proactive notices as an in-app notification (warning if the task has lastError), plus a system notification if the window is hidden and permission is granted. Notices present at first load are not announced (App.tsx:3812-3840)
- botAction requires daemon capability "bots.v1"; 45s timeout (main/index.ts:1652, :1657)

### Conversation list — medium
Sources: bots/BotConversationList.tsx, bots/bot-helpers.ts, bots/bots.css
Reached from: bots/BotsModePane.tsx:406; for the master bot with work reminders it sits inside ReminderSidebar's "Chats" tab (bots/BotsModePane.tsx:464-469)
Actions:
- [x] Select a thread (bots/BotConversationList.tsx:275) — built (BotView.swift)
- [-] "Search chats" toggles a search field and resets the query (bots/BotConversationList.tsx:163-167) — dropped: the field is there without a click from nine chats on; fewer are seen at a glance
- [x] Search field autofocuses; Escape clears and closes; "Clear search" X (bots/BotConversationList.tsx:187-205) — built, Esc and X empty it, as in every search of the app; it does not take the focus by itself, since it is always there; unverified
- [x] "New chat"; disabled + spinner while creating (bots/BotConversationList.tsx:168-181) — built (BotView.swift)
- [x] Channel filters "All", "App", "Groups", "DMs" with counts; shown if Feishu is enabled or any Feishu thread exists (bots/BotConversationList.tsx:130, :209-234) — built, unverified (Feishu)
- [x] "Delete conversation" (not on the primary thread), confirm "Archive this side chat?"; the action is `thread.archive` (bots/BotConversationList.tsx:322-344; App.tsx:3898) — built (BotView.swift)
States:
- [x] No threads: "Initializing primary thread; create Side Chats anytime…"; no match: "No conversations match your filter." (bots/BotConversationList.tsx:237-245) — built (BotView.swift)
- [x] Row: channel icon (pin primary, bell reminder, group, person, bubble), green running dot, title, unread pill, time (bots/BotConversationList.tsx:52-66, :277-291) — built (BotView.swift)
- [x] Feishu rows only: channel tag, last speaker, admin shield, message count (bots/BotConversationList.tsx:293-316) — built, unverified (Feishu)
- [x] Preview line; "Preparing reminder…" while a reminder thread still shows its raw task prompt (bots/BotConversationList.tsx:255-258) — built (BotView.swift)
API: none directly
Non-obvious (would be lost in a rewrite):
- Primary first, then newest updated (bots/BotConversationList.tsx:135-138)
- Search covers chat name, title, sender name and ID, preview, Feishu chat ID (bots/BotConversationList.tsx:142-149)
- Injected `<prospero_memory_context>` is stripped from previews (bots/BotConversationList.tsx:255; protocol/bots.ts:193)
- Preview hidden when equal to the title (bots/BotConversationList.tsx:317)
- Delete button is visible only on hover or keyboard focus (bots/bots.css:578-604)
- Time format: "Just now", "5m", today "HH:MM", else "M/D" (bots/bot-helpers.ts:97-116)
- Titles "⏰ 工作提醒 · <12 hex>" display as "工作提醒"; the real name must stay intact for matching (bots/bot-helpers.ts:77-85)

### Work reminders board (master bot side panel) — large
Sources: bots/ReminderSidebar.tsx, bots/reminder-items.ts, bots/reminder-sidebar.css, page-request.ts
Reached from: bots/BotsModePane.tsx:464-468, only for the master bot when a task name matches `工作提醒 · <12 hex>`; it then wraps the conversation list
Actions:
- [x] Tabs "To do" (with count of my items) / "Chats"; opens on "To do" (bots/ReminderSidebar.tsx:138, :228-238) — built (BotTodos.swift)
- [x] "Search to-dos" with "Clear" (bots/ReminderSidebar.tsx:243-262) — built (BotTodos.swift)
- [x] Round checkbox: "Complete" / "Restore"; disabled while a job for the item is active (bots/ReminderSidebar.tsx:324-338) — built (BotTodos.swift)
- [x] Collapse/expand groups "My actions", "Waiting", "Unassigned", "Completed" (bots/ReminderSidebar.tsx:154-159, :297-313) — built (BotTodos.swift)
- [x] "Add to list" on unassigned items; "Unassign" moves them back (bots/ReminderSidebar.tsx:347-353) — built (BotTodos.swift)
- [x] "Source" opens the Feishu link in the browser; turns into "Retry" on failure (bots/ReminderSidebar.tsx:367-377) — built (BotTodos.swift)
- [x] "Delegate", or "Try again" after an unfinished job, opens the inline form; only in "My actions" with destinations loaded and no error (bots/ReminderSidebar.tsx:321, :354-366) — built (BotTodos.swift)
- [x] Job status link: a done job opens the result dialog, any other state opens the thread (bots/ReminderSidebar.tsx:101-112, :381-402) — built (BotTodos.swift)
- [x] "Stop" on an active job, no confirmation (bots/ReminderSidebar.tsx:403-411) — built (BotTodos.swift)
- [x] "Revise" on a done job (bots/ReminderSidebar.tsx:412-416) — built (BotTodos.swift)
- [x] Result dialog "Result": "Open chat", "Accept result" (ticks the item; hidden if already done, disabled if a newer job exists) (bots/ReminderSidebar.tsx:187-227) — built (BotTodos.swift)
- [x] "Some reminders failed. Retry" and "Retry loading progress" (bots/ReminderSidebar.tsx:264-273) — built (BotTodos.swift)
States:
- [x] "Loading reminders…", "No work reminders yet", "No matching items" (bots/ReminderSidebar.tsx:280-290) — built (BotTodos.swift)
- [-] "Changes could not be saved" when localStorage fails (bots/ReminderSidebar.tsx:274-278) — dropped: obsolete, no localStorage
- [x] Item: text, "<M/D> received" with full-date tooltip, tag "Reply" or "Mentioned" (bots/ReminderSidebar.tsx:340-346) — built, unverified
- [x] Job labels: "Result", "Review result", "Input needed", "Failed", "Stopped", "Paused", "Queued", "In progress" (bots/ReminderSidebar.tsx:386-400) — built (BotTodos.swift)
- [x] Item error "Check the chat and workspace before retrying." (bots/ReminderSidebar.tsx:428-435) — built (BotTodos.swift)
- [x] Footer "From reminders · Checked locally" (bots/ReminderSidebar.tsx:446) — built, unverified
API: readTimeline (limit 12), readTimelineText, cancelSessionPage (bots/reminder-items.ts:80, :89; page-request.ts:10); openExternal (bots/ReminderSidebar.tsx:180); botWork `reminders`, `list`, `delegate`, `cancel` (bots/ReminderDispatch.tsx:15; bots/ReminderSidebar.tsx:105, :126, :407); onBotWorkChanged (bots/ReminderDispatch.tsx:27)
Non-obvious (would be lost in a rewrite):
- To-dos are not daemon data: they are parsed out of the first user message of each matching reminder thread. Port the parser exactly, including its Chinese headings and anti-injection rules (bots/reminder-items.ts:5-9, :26-63)
- Thread must be desktop, have lastProactiveAt, match a current task name and the title pattern (bots/ReminderSidebar.tsx:42-50)
- Only known Feishu/Lark link shapes are accepted as source (bots/reminder-items.ts:18-22). Items over 300 chars or generic phrases are dropped (:59)
- Long bodies: up to 64 parts, 256,000 bytes, generation must not change (bots/reminder-items.ts:84-95)
- Dedupe by source link (ignoring position) + kind + text, newest wins. Items without a link are never merged (bots/reminder-items.ts:65-75)
- Item ID is `sessionId/lineIndex`. Consequence: an item repeated in a newer digest gets a new ID, so it shows up unticked again
- Threads load one after another and are cached per session; a change in the thread set aborts and restarts (bots/ReminderSidebar.tsx:54-83). Shared request queue: 4 concurrent, 128 waiting (request-queue.ts:7)
- "Completed" and "Unassigned" start collapsed; searching forces all open and disables collapsing (bots/ReminderSidebar.tsx:144, :294, :302)
- Group state, query and open form live only while the panel is open (listOpen unmounts it, bots/BotsModePane.tsx:463). Both tabs stay mounted
- Group headers are sticky; done items struck through (bots/reminder-sidebar.css:55-59, :76)
- Panel is wider than the plain list: clamp(282px, 27%, 354px); max 320px in narrow mode (bots/reminder-sidebar.css:2, :84)

### Delegate form — medium
Sources: bots/ReminderDispatch.tsx, shared/reminder-dispatch.ts, main/reminder-dispatch.ts
Reached from: bots/ReminderSidebar.tsx:420, inline under a to-do item
Actions:
- [x] "Project and workspace" picker, with "Suggested · " on the recommended entry and "Temporary session" for the empty one (bots/ReminderDispatch.tsx:106-124) — built (BotTodos.swift)
- [x] Mode: "Analyze", "Draft", "Code" (bots/ReminderDispatch.tsx:127-139) — built (BotTodos.swift)
- [x] Instructions, max 2000 chars; text kept per mode (bots/ReminderDispatch.tsx:140-148) — built (BotTodos.swift)
- [x] "Confirm and run": needs a destination and text, and a folder for Code (bots/ReminderDispatch.tsx:77, :156) — built (BotTodos.swift)
- [x] "Close" X (bots/ReminderDispatch.tsx:102) — built (BotTodos.swift)
States:
- [x] Hint: "Read-only. Results stay in chat." / "Local edits and tests. No commits or pushes." / "Select a local folder for code changes." (bots/ReminderDispatch.tsx:149-155) — built (BotTodos.swift)
- [x] Shows "Basic Memory · <project>" and full path or "Isolated folder" (bots/ReminderDispatch.tsx:125-126) — built, the folder, or that it is one of its own, above "Confirm and Run"; unverified
- [x] Closes only on success; on success also jumps to the reminder's thread (bots/ReminderDispatch.tsx:97; bots/ReminderSidebar.tsx:128) — built (BotTodos.swift)
API: botWork `delegate` (via the sidebar's send)
Non-obvious (would be lost in a rewrite):
- Suggestion = longest matching project name or hint, only if unique; otherwise the user must choose (shared/reminder-dispatch.ts:14-27)
- Default mode is Draft if the text has report/mail-type words, else Analyze (shared/reminder-dispatch.ts:29-31). Default instructions exist for those two; Code starts empty (bots/ReminderDispatch.tsx:59-71)
- Folder destinations are offered only if the bot allows cross-workspace (bots/ReminderDispatch.tsx:35); re-checked in main (main/bot-work.ts:127)
- Destinations = empty one + `reminder-projects.json` in the desktop state folder + registered projects. Excluded: root, home folder, managed bot workspaces, non-canonical paths (main/reminder-dispatch.ts:7-44)
- The worker brief sets the safety limits per mode (main/reminder-dispatch.ts:66-85)

### Parallel work (master desktop chat) — large
Sources: bots/ParallelWork.tsx, shared/bot-work.ts, main/bot-work.ts; host ChatPane.tsx:1333-1345, :1500-1509
Reached from: ChatPane.tsx:1333, on when the bot is master and the thread's channel is "desktop" (bots/BotsModePane.tsx:534)
Actions:
- [x] Send from the composer: text (+ images) is routed locally first (bots/ParallelWork.tsx:90-136) — built (Bots.swift)
- [x] Greeting/small talk: goes to the real session as a normal message (shared/bot-work.ts:62; bots/ParallelWork.tsx:93) — built (Bots.swift)
- [x] "What's running" type question or `/status`: local answer listing pending items (shared/bot-work.ts:56-61; bots/ParallelWork.tsx:116-124) — built (Bots.swift)
- [x] Typed pause / resume / cancel / retry, optionally "#n", "第n个" or a topic word: controls that job, local acknowledgement (shared/bot-work.ts:64-110; bots/ParallelWork.tsx:125-133) — built (Bots.swift)
- [x] Unclear reference: "Which one do you mean? You can tell me the topic." (bots/ParallelWork.tsx:114) — built (Bots.swift)
- [x] Follow-up phrasing: new job linked to an earlier one (`after`) (shared/bot-work.ts:111) — built (Bots.swift)
- [x] Anything else, or any message with attachments: new job (bots/ParallelWork.tsx:92, :94-96) — built (Bots.swift)
- [x] Job waiting for approval or an answer: permission/question cards appear inline in that turn (bots/BotQaListView.tsx:598; ChatPane.tsx:1239-1249) — built (ChatTurn.swift)
States:
- [x] Job states: queued, starting, running, waiting, pausing, cancelling, paused, cancelled, failed, done (shared/bot-work.ts:4-14) — built (Bots.swift)
- [x] "Unable to load the latest messages." above the composer (bots/ParallelWork.tsx:74; ChatPane.tsx:1879) — built, said in the status line after two failures in a row; unverified
- [-] Any main-process error becomes one generic Chinese message (main/index.ts:1645-1647) — dropped: obsolete, the real error is shown
API: botWork `list`, `submit`, `pause`, `resume`, `cancel`, `retry`; onBotWorkChanged (bots/ParallelWork.tsx:73, :78, :95, :126)
Non-obvious (would be lost in a rewrite):
- The router's phrases are Chinese (plus hi/hello/thanks and /status). English control phrases become new jobs
- Merge: a job is shown after the transcript item that was last when it was sent; if that item is gone it goes to the top. Reminder jobs go to the end (bots/ParallelWork.tsx:11-45)
- Local acknowledgements are lost on restart or thread change (bots/ParallelWork.tsx:50, :68)
- Queue runs in Electron main: 1.4s tick, 5 parallel by default (1-8), at most 100 queued (main/bot-work.ts:29, :87, :196). It stops when the app quits; jobs with a worker are reconciled on next start, slot-holding ones without a worker become failed (:82-84)
- Persisted at `<desktop state folder>/bot-work-v1.json` (see section 2), mode 0600, atomic rename (main/bot-work.ts:71, :97-103). Finished jobs are never removed
- Each job = child session "Prospero Bot", strict approval, no auto-approve, same agent/account/model as the parent, in its own folder under bots/master/workspace (main/bot-work.ts:320-336). Archived when finished, retry after 350 and 1200ms (:367-380)
- Worker ID is saved before sending, and an uncertain send is never repeated (main/bot-work.ts:52-53, :338-339)
- A read-only safety text is prepended; a linked job adds up to 24,000 chars of the earlier exchange (main/bot-work.ts:31, :347-353)
- A linked job waits for its predecessor and fails if that failed or was cancelled (main/bot-work.ts:288-292). Two jobs in one folder never overlap if either is Code (:278-287)
- Parent is verified each time: master bot, desktop thread, active, same agent, workspace and account (main/bot-work.ts:112-143)
- Pause/cancel interrupts at most every 5s until the session stops (main/bot-work.ts:396-400). Resume and retry start a fresh session; a reminder job cannot be retried, only delegated again (:230-238)
- No turn end after 8 checks counts as failed (main/bot-work.ts:407-412)
- Limits: 6 images (png/jpeg/gif/webp), 7M base64 chars each, 14M total; prompt 60,000; result cut at 128,000 (main/bot-work.ts:30, :34-50, :184, :426-437)
- A stale reply is dropped by a serial counter (bots/ParallelWork.tsx:57-59)

### Bot chat views: Messages / Q&A table — large
Sources: bots/BotQaListView.tsx, bots/bots.css; toolbar in ChatPane.tsx:1748-1814
Reached from: ChatPane.tsx:1816-1842 in bot mode, unless the view mode is "Timeline" (then the normal timeline)
Actions:
- [-] View picker "Messages" (default), "Q&A table", "Timeline" (ChatPane.tsx:1804-1810) — dropped: the Q&A table is part of Messages
- [x] "Find in chat": replaces the title with a search field; Escape or X closes and clears; hidden in Timeline and in empty chats (ChatPane.tsx:1750-1768, :1798-1803) — built, the same find as in any conversation, which also looks through older messages; chat.py history
- [x] "Copy" copies all answers of a turn, "Copied" for 1.5s (bots/BotQaListView.tsx:429-444, :710-722) — built, the copy button copies all answers, the icon becomes a check mark for a moment; unverified
- [x] "Process" / "Hide" opens the reasoning and tool drawer; "Collapse" inside. Q&A table only, because Messages drops activity (bots/BotQaListView.tsx:333, :694-709, :729-738) — built (ChatTurn.swift)
- [-] "Show earlier activity": 120 more each time (bots/BotQaListView.tsx:379, :740-749) — dropped: the Q&A table is part of Messages
- [x] "Read full question" / "Read full answer" for truncated text (bots/BotQaListView.tsx:580-591, :609-620) — built (ChatText.swift)
- [x] "Show instructions" / "Hide instructions" on reminder turns, Q&A table only (bots/BotQaListView.tsx:528-538) — built, the scheduled line folds out; unverified
- [x] "View N earlier turns", "View newer turns", "Jump to latest", floating scroll button (bots/BotQaListView.tsx:882-896, :944-967, :971) — built (ChatView.swift)
- [-] "Clear search" on the no-match screen (bots/BotQaListView.tsx:876) — dropped: the Q&A table is part of Messages
- [x] Unresolved permission and question cards inline (bots/BotQaListView.tsx:312-317, :642-649) — built (ChatTurn.swift)
States:
- [-] Empty chat: avatar, name, description or "Send a message to start the conversation." (bots/BotQaListView.tsx:845-863) — dropped: no hero for an empty chat
- [x] "No matching Q&A turns" (bots/BotQaListView.tsx:865-880) — built (FindBar.swift)
- [x] Working: Messages shows "Working…"; the table shows "Running tool: X", "Reasoning…", "Coordinating subtask…", "Drafting answer…" (bots/BotQaListView.tsx:143-159, :462) — built, the line of the running turn names the step; rich.py
- [x] No answer: "Couldn’t finish this request. Please try again.", "This turn stopped without a text answer.", "This turn completed without a text answer.", "Paused for now.", "Stopped." (bots/BotQaListView.tsx:630-639) — built, "… without an answer"; rich.py
- [x] Status pill "Running", "Failed", "Stopped", "Done" (Done only in the table) (bots/BotQaListView.tsx:657-677) — built (ChatTurn.swift)
- [x] "(Empty message)", "(Continued turn)", "Follow-up", "Scheduled reminder" (bots/BotQaListView.tsx:526, :543, :562) — built, "(Empty message)", "Continued", "follow-up", "Scheduled"; unverified
- [x] Feishu threads have no composer, only error banners (ChatPane.tsx:1871-1877) — built (BotView.swift)
API: writeClipboard (bots/BotQaListView.tsx:432)
Non-obvious (would be lost in a rewrite):
- Assistant text is withheld until the turn completes: no streaming in these two views. "Commentary" answers are always hidden (bots/BotQaListView.tsx:318-322)
- Tool errors show only as a failed turn, and only if there is no answer (bots/BotQaListView.tsx:323-326)
- Feishu header line `[飞书群聊: X | 发言人: Y (role)]` is parsed into chat, speaker and admin badge; injected memory is stripped (bots/BotQaListView.tsx:72-89; protocol/bots.ts:206-242)
- Unknown `ou_` IDs over 14 chars are shortened to 7…4; an unknown admin shows as "Admin" (bots/BotQaListView.tsx:91-118)
- 120 turns per window (chat-events.ts:33); search covers all loaded turns, not just the window (bots/BotQaListView.tsx:829-834)
- Auto-scroll only when at latest, live and not searching (bots/BotQaListView.tsx:837). Every turn is a scroll anchor with a stable key (bots/BotQaListView.tsx:926). Rows use content-visibility with a 10rem size guess (components/ui/message-scroller.tsx:74)
- Messages: Copy row appears on hover/focus only, pinned while "Copied" (bots/bots.css:822-828). User bubble right, max 82%, 94% when narrow (:788-791, :929); reading width 880px (:774); reminder turns get a left rule, no bubble (:830-843)
- Table: 4 columns, sticky header; single column at <= 780px (bots/bots.css:936, :942-945, :1252-1275)
- Search clears on session change (ChatPane.tsx:1338); sending from Timeline switches to Messages, but only for queue-routed messages (ChatPane.tsx:1501-1503)

### Bot editor dialog — large
Sources: bots/BotEditorDialog.tsx, bots/FeishuAccessControlPanel.tsx, workspace/LaunchModelFields, model-sources/SourceSelector
Reached from: App.tsx:4422-4447; opened from the roster, header Settings, Skills tab, Memory/Access dialog, "Create Sub-Bot"
Actions:
- [x] Sections "Identity & Persona", "Agent & Model", "Feishu IM (Optional)" (state dot), "Access & Admins" (admin count) (bots/BotEditorDialog.tsx:431-452) — built (BotSettings.swift)
- [x] Templates "Researcher", "Advisor", "Feishu Assistant", create mode only; overwrite avatar, name, description, prompt, collaboration (bots/BotEditorDialog.tsx:72-116, :517-543) — built (BotSettings.swift)
- [x] Avatar (max 8 chars) and 8 emoji presets (bots/BotEditorDialog.tsx:70, :550-587) — built, "Other…" in the menu of signs; unverified
- [x] Name (required), short description, system prompt (bots/BotEditorDialog.tsx:563-616) — built (BotSettings.swift)
- [x] Switch "Multi-Bot Collaboration" (bots/BotEditorDialog.tsx:630) — built (BotSettings.swift)
- [x] Provider "Subscription" / "Model Source" (bots/BotEditorDialog.tsx:651-665) — built (BotSettings.swift)
- [x] Agent: Codex, Claude Code, Antigravity (AGY), DeepSeek Harness, Pi, OpenCode; DeepSeek not with Model Source (bots/BotEditorDialog.tsx:61-68, :686) — built (BotSettings.swift)
- [x] Account, model, custom model, effort; or source, route, effort with refresh (bots/BotEditorDialog.tsx:694-759) — built (BotSettings.swift)
- [x] Feishu: enable switch, domain (Feishu/Lark), group trigger ("Reply only on @mention" / "Respond to all group messages"), App ID, App Secret, streaming card switch (bots/BotEditorDialog.tsx:776-855) — built (BotSettings.swift)
- [x] "Test connection": needs an App ID (bots/BotEditorDialog.tsx:860-869) — built (BotSettings.swift)
- [x] Expandable "3-Step Feishu Open Platform Setup" (bots/BotEditorDialog.tsx:882-891) — built (BotSettings.swift)
- [x] Access policy and admins, applied on save (bots/BotEditorDialog.tsx:895-909) — built (BotSettings.swift)
- [x] "Delete Bot", then "Confirm delete" / "Cancel"; sub-bots only (bots/BotEditorDialog.tsx:926-942) — built (BotSettings.swift)
- [x] "Cancel", "Save changes" / "Create Bot" (bots/BotEditorDialog.tsx:945-951) — built (BotSettings.swift)
States:
- [x] Titles "Configure Master Bot" + "Master" badge, "Edit Bot · name", "Create Sub-Bot" (bots/BotEditorDialog.tsx:465-475) — built (BotSettings.swift)
- [x] "Connection verified" / "Connection check failed" + message (bots/BotEditorDialog.tsx:872-880) — built (BotSettings.swift)
- [x] "Action failed" bar; fields disabled while saving (bots/BotEditorDialog.tsx:913-921) — built (BotSettings.swift)
- [x] Account fallback "Local DeepSeek CLI" / "Local default" (bots/BotEditorDialog.tsx:705-710) — built (BotSettings.swift)
- [x] Secret placeholder "Saved secret (leave blank to keep)" (bots/BotEditorDialog.tsx:838-842) — built (BotSettings.swift)
API: botAction `create`, `update`, `delete`, `feishu.test` (bots/BotEditorDialog.tsx:402-403, :421, :322); model source action `bind` (:350); model lookups via useLaunchModels / useModelSources (outside this area)
Non-obvious (would be lost in a rewrite):
- Fields load once per open + bot + section, so background refreshes do not overwrite typing (bots/BotEditorDialog.tsx:196-203)
- autoMemory, proactiveNotifications and customWorkspace are not editable here and are copied from the live bot at save time (bots/BotEditorDialog.tsx:374, :385-388)
- The secret is never shown; blank sends null = keep (bots/BotEditorDialog.tsx:393)
- Model Source binds first and uses the returned account; effort is dropped for openai_chat_completions routes (bots/BotEditorDialog.tsx:346-372)
- Changing agent resets account, model, custom model and effort (bots/BotEditorDialog.tsx:677-684). Custom model wins over the picked one (:314)
- API-profile and model-source accounts are left out of the account list (bots/BotEditorDialog.tsx:183-189)
- Cannot close while saving; otherwise closing drops edits without a warning (bots/BotEditorDialog.tsx:455)
- After save the bot is selected; after delete, master (App.tsx:4437-4444)
- At <= 680px window width the section list becomes a horizontal strip (bots/bots.css:1653-1678)

### Memory and Feishu access dialog (inspector) — large
Sources: bots/BotInspectorSheet.tsx, bots/FeishuAccessControlPanel.tsx
Reached from: bots/BotsModePane.tsx:627-638; via "Markdown View" on the Memory tab and "Access ACL" on the Skills tab
Actions:
- [x] Tabs "Memory" (entry count) and "Feishu & Access" (admin count) (bots/BotInspectorSheet.tsx:574-603) — built (BotMemory.swift)
- [x] "Edit Bot" (persona) and "Edit Credentials" (Feishu) close this and open the editor (bots/BotInspectorSheet.tsx:604, :1030; bots/BotsModePane.tsx:634-637) — built (BotMemory.swift)
- [x] Search entries, "Refresh", "New" (bots/BotInspectorSheet.tsx:628-651) — built, bots.py
- [x] Scope filters "All", "Global", "Group", "Personal", "Member" with counts (bots/BotInspectorSheet.tsx:654-678) — built, appears when there is more than one kind; unverified
- [x] Select an entry; asks "Discard changes?" when switching with unsaved edits (bots/BotInspectorSheet.tsx:322-332) — built (BotMemory.swift)
- [x] Edit display name (not for global) and Markdown text; "Save" (bots/BotInspectorSheet.tsx:869-881, :928-939, :956-966) — built, bots.py
- [x] "Delete", or "Reset" for global, then "Confirm delete" / "Confirm reset" (bots/BotInspectorSheet.tsx:890-927) — built (BotMemory.swift)
- [x] New entry: scope Group / Personal / Member, label, chat ID with "Pick group..." list, group name, user Open ID, user name, "Create & edit" (bots/BotInspectorSheet.tsx:720-861) — built (BotMemory.swift)
- [x] "Reconnect" Feishu, if enabled (bots/BotInspectorSheet.tsx:1019-1029) — built (BotSettings.swift)
- [x] Access policy and admins, saved immediately (bots/BotInspectorSheet.tsx:1044-1050) — built (BotSettings.swift)
States:
- [x] List and entry spinners; "No memory entries match this filter."; "Empty" preview (bots/BotInspectorSheet.tsx:680-690, :709, :951) — built (BotMemory.swift)
- [x] "Saved and active for upcoming turns." (bots/BotInspectorSheet.tsx:969-973) — built (BotMemory.swift)
- [x] "Error" banner; missing-ID messages (bots/BotInspectorSheet.tsx:405-412, :611-618) — built (BotMemory.swift)
- [x] Feishu card: state, bot name, App ID, trigger, last error, or the "currently disabled" hint (bots/BotInspectorSheet.tsx:982-1016) — built (BotSettings.swift)
API: botAction `memory.list`, `memory.entry.read`, `memory.entry.write`, `memory.entry.delete`, `feishu.reconnect`, `feishu.access.update` (bots/BotInspectorSheet.tsx:206, :174, :341, :376, :463, :480); subscribeBots (:261)
Non-obvious (would be lost in a rewrite):
- Opens on the active thread's Feishu chat entry, else global (bots/BotInspectorSheet.tsx:248-256)
- Reloads quietly on every bot update while the Memory tab is open; unsaved text survives unless the entry disappeared (bots/BotInspectorSheet.tsx:213-224, :259-264)
- Closing with unsaved edits asks first (bots/BotInspectorSheet.tsx:532-535)
- Gaps in that guard today: "Edit Bot" / "Edit Credentials" skip it (bots/BotsModePane.tsx:634-637); clicking the already selected entry reloads and drops edits (bots/BotInspectorSheet.tsx:324-325); creating a new entry drops them (:445-450)
- Existing data loss: "Create & edit" always writes empty content and never checks for an existing key, and "Pick group..." offers chats that already have an entry. Picking one blanks its memory (bots/BotInspectorSheet.tsx:426-436, :498-505; the daemon overwrites the file: apps/daemon-rs/src/bots.rs:3534). Do not port this
- Memory text is limited to 256 KB by the daemon (apps/daemon-rs/src/bots.rs:3444)
- Keys: `global`, `chat:<id>`, `user:<id>`, `member:<chat>:<user>`; IDs reduced to letters, digits, . _ - (bots/BotInspectorSheet.tsx:108-110, :414-419)
- Known groups come from memory entries, threads and recent senders (bots/BotInspectorSheet.tsx:495-530)
- Sequence counters discard stale list/entry replies (bots/BotInspectorSheet.tsx:162-163)

### Feishu access control (shared panel) — medium
Sources: bots/FeishuAccessControlPanel.tsx
Reached from: bots/BotEditorDialog.tsx:897 (saves with the form), bots/BotInspectorSheet.tsx:1044 (saves immediately)
Actions:
- [x] Policy cards "Admins only", "Admin DM · Everyone in groups", "Everyone" (bots/FeishuAccessControlPanel.tsx:104-133, :150-177) — built (BotSettings.swift)
- [x] Add admin by Open ID + optional name; "Remove" (bots/FeishuAccessControlPanel.tsx:223-233, :251-284) — built (BotSettings.swift)
- [x] Recent visitors: "Make admin" / "Revoke" (bots/FeishuAccessControlPanel.tsx:343-364) — built (BotSettings.swift)
States:
- [x] No admins: text differs by policy (incoming messages are paused unless "Everyone") (bots/FeishuAccessControlPanel.tsx:237-249) — built (BotSettings.swift)
- [x] Visitor badges "Admin" / "Blocked"; list hidden when empty (bots/FeishuAccessControlPanel.tsx:290, :323-331) — built (BotSettings.swift)
- [x] Fixed note "Non-admin tamper protection (always on)" (bots/FeishuAccessControlPanel.tsx:179-192) — built (BotSettings.swift)
- [x] Inline validation errors (bots/FeishuAccessControlPanel.tsx:286) — built (BotSettings.swift)
API: none; parent saves
Non-obvious (would be lost in a rewrite):
- Max 50 admins; ID 1-120 chars of letters, digits, _ and - (bots/FeishuAccessControlPanel.tsx:27, :60, :82)
- Adding an existing ID with a name renames it (bots/FeishuAccessControlPanel.tsx:70-81)
- No confirmation for policy change or removal, also in immediate mode

### Tasks tab — medium
Sources: bots/BotTasksPanel.tsx, protocol/bots.ts
Reached from: bots/BotsModePane.tsx:439
Actions:
- [x] "New Task"; presets "Daily Morning Brief", "Hourly Heartbeat", "Remind me in 1h" prefill the dialog (bots/BotTasksPanel.tsx:57-85, :282, :292-303) — built, "Hourly check" too; the presets stand at the head of every new task
- [x] Per task: "Run now", "Pause" (enabled) or "Resume" (paused), "Edit", "Delete" with confirm "Delete this background task?" (bots/BotTasksPanel.tsx:249-254, :395-440) — built (BotTasks.swift)
- [x] Dialog: name, prompt, type (Recurring Cron / Heartbeat / One-time Reminder), delivery (Primary Thread / New Side Chat) (bots/BotTasksPanel.tsx:461-500) — built (BotTasks.swift)
- [x] One-time: "In 15m", "In 1h", "In 3h", "Tomorrow 09:00", or a date-time picker (bots/BotTasksPanel.tsx:502-530; protocol/bots.ts:84-93) — built (BotTasks.swift)
- [x] Recurring: "Daily 08:00", "Hourly", "Mon 09:00", or raw RRULE text (bots/BotTasksPanel.tsx:531-553; protocol/bots.ts:71-80) — built (BotTasks.swift)
- [x] Switch "Push Proactive App Alert"; optional Feishu chat ID with suggestions, if Feishu is enabled (bots/BotTasksPanel.tsx:555-586) — built (BotTasks.swift)
- [x] "Create Task" / "Save Changes": needs name and prompt (bots/BotTasksPanel.tsx:599) — built (BotTasks.swift)
States:
- [x] "No background tasks yet" (bots/BotTasksPanel.tsx:312-324) — built (BotTasks.swift)
- [x] Badges: type and "Active" / "Paused" / "Done"; schedule, "Next: …", delivery, "Feishu push" (bots/BotTasksPanel.tsx:338-382) — built (BotTasks.swift)
- [x] "Last summary:" or "Last error:" (bots/BotTasksPanel.tsx:384-393) — built (BotTasks.swift)
- [x] Error banner on the page; separate one in the dialog (bots/BotTasksPanel.tsx:306, :589) — built (BotTasks.swift)
API: botAction `task.create`, `task.update`, `task.pause`, `task.resume`, `task.delete`, `task.run` (bots/BotTasksPanel.tsx:206, :222, :258)
Non-obvious (would be lost in a rewrite):
- A focused task gets keyboard focus, an outline, and scrolls into view (bots/BotTasksPanel.tsx:109-112; bots/bots.css:328)
- One task action at a time for the whole page; clicks on other tasks are silently ignored (bots/BotTasksPanel.tsx:248)
- One-time with no time set = one hour from now (bots/BotTasksPanel.tsx:200-202). RRULE is not checked here
- Prompts starting "请仅逐字复述下方提醒" show as "Automated reminder" (bots/BotTasksPanel.tsx:358)
- Relative "Next" text has no timer of its own; the pane's 60s tick refreshes it (bots/BotsModePane.tsx:127-130)

### Memory tab — medium
Sources: bots/BotMemoryPanel.tsx
Reached from: bots/BotsModePane.tsx:441
Actions:
- [x] Add: category, text, "Pin" toggle, "Save"; Enter submits (bots/BotMemoryPanel.tsx:214-257) — built, bots.py
- [x] Category filters with counts; search text, scope and category (bots/BotMemoryPanel.tsx:71-83, :261-300) — built (BotMemory.swift)
- [x] Card: "Pin" / "Unpin", "Edit" (inline category + text), "Delete (undoable)" without confirmation (bots/BotMemoryPanel.tsx:347-410) — built (BotMemory.swift)
- [x] "Restore" for recently removed (bots/BotMemoryPanel.tsx:433-441) — built (BotMemory.swift)
- [x] "Markdown View", or "Scoped Markdown" in a Feishu thread, opens the dialog above (bots/BotMemoryPanel.tsx:205-210) — built (BotMemory.swift)
States:
- [x] "No memory cards yet" / "No matching memories" (bots/BotMemoryPanel.tsx:309-325) — built (BotMemory.swift)
- [x] Badges: category, "Auto" / "Manual", "Pinned" (bots/BotMemoryPanel.tsx:335-345) — built (BotMemory.swift)
- [x] Error banner; buttons disabled for the busy card (bots/BotMemoryPanel.tsx:303, :351) — built (BotMemory.swift)
API: botAction `memory.item.add` (scope global, source manual), `memory.item.update`, `memory.item.delete`, `memory.item.restore` (bots/BotMemoryPanel.tsx:92, :116, :138, :160, :178)
Non-obvious (would be lost in a rewrite):
- Categories: Profile, Preference, Habit, Project, Rule, Fact (protocol/bots.ts:13-24); new items default to Preference (bots/BotMemoryPanel.tsx:56)
- Only the first 5 removed items are listed, though the count is the full total (bots/BotMemoryPanel.tsx:424, :428)
- No client-side sorting; pinned cards are not moved up, only outlined (bots/bots.css:1805)

### Skills tab (capabilities) — small
Sources: bots/BotCapabilitiesPanel.tsx, bots/bot-helpers.ts
Reached from: bots/BotsModePane.tsx:451
Actions:
- [x] "Edit Persona & Model" (bots/BotCapabilitiesPanel.tsx:123) — built (BotSettings.swift)
- [x] Switches "Auto Active Memory", "Proactive Notifications", "Multi-Bot Team Dispatch", saved at once (bots/BotCapabilitiesPanel.tsx:149, :169, :189) — built (BotSettings.swift)
- [x] Feishu "Reconnect" and "Access ACL" when enabled (bots/BotCapabilitiesPanel.tsx:238-258) — built (BotSettings.swift)
- [x] "Configure Feishu" / "Connect Feishu (Optional)" (bots/BotCapabilitiesPanel.tsx:259) — built (BotSettings.swift)
States:
- [x] Feishu state and policy chips (bots/BotCapabilitiesPanel.tsx:217-226); states "Feishu connected", "Connecting", "Reconnecting", "Feishu error", "Feishu off" (bots/BotInspectorSheet.tsx:46-62) — built (BotSettings.swift)
- [x] All switches disabled while one saves; error banner (bots/BotCapabilitiesPanel.tsx:96, :151) — built (BotSettings.swift)
API: botAction `update`, `feishu.reconnect` (bots/BotCapabilitiesPanel.tsx:53, :70)
Non-obvious (would be lost in a rewrite):
- There is no partial update: a switch resends the whole bot, with appSecret null meaning "keep" (bots/bot-helpers.ts:46-75)
- autoMemory and proactiveNotifications can be changed only here

## 1.10 Swarm mode

### Swarm entry points (sidebar, tab strip, palette) — medium
Sources: App.tsx (relevant parts only), app-shell/WorkspaceTabs.tsx, workspace/ContextDock.tsx, swarm/swarm.css
Reached from: App shell. `selectSwarm` (App.tsx:3794) switches to workspace mode + workspaces view and clears the remote workspace; `openNewSwarm(workspace?)` (App.tsx:3800) does the same, then opens the dialog.
Actions:
- [x] Project row in sidebar: active swarms of that project listed as sub-rows above its sessions; click selects; count = working if >0 else waiting (App.tsx:1440, App.tsx:1542, App.tsx:1545) — built (Sidebar.swift)
- [x] Sidebar section "Swarms": active swarms whose workspace maps to no known project; collapsible, open by default; nested collapsible "Archived" (closed by default) (App.tsx:883, App.tsx:886, App.tsx:888, App.tsx:1908, App.tsx:1931) — built (Sidebar.swift)
- [x] If there are no unmapped active swarms the same section becomes "Archived Swarms" (App.tsx:1906). "Archived" list = every status other than `active`, so `completed` too (App.tsx:895) — built (Sidebar.swift)
- [x] Sidebar item click -> open swarm; tooltip = title · workspace, or title · status when archived (App.tsx:904, App.tsx:906) — built (Sidebar.swift)
- [x] Project context menu item "New Swarm", prefilled with the project (App.tsx:1510) — built (Sidebar.swift)
- [x] New Session dialog, "New Swarm" button beside the tabs: closes that dialog, passes the chosen local path (none if remote); hidden in bot mode (App.tsx:2689, App.tsx:2699) — built, (NewSession.swift)
- [x] Command palette "New Swarm (/swarm)" (App.tsx:3075, App.tsx:3079) — built (Palette.swift)
- [-] Workspace tab strip: one tab per active swarm plus the open one, scoped to the active workspace, falling back to all if none match (app-shell/WorkspaceTabs.tsx:172); click opens (app-shell/WorkspaceTabs.tsx:243); X "Close Swarm tab" (app-shell/WorkspaceTabs.tsx:260) — dropped: the sidebar lists every swarm; tabs hold what was opened
- [-] Dock tool tab "Swarm" (workspace/ContextTabs.tsx:11, workspace/ContextDock.tsx:76) — dropped: the dock's pane is part of Details
States:
- [x] Section hidden when it would be empty (App.tsx:896); tab strip gets no swarms when unsupported (App.tsx:4314) — built (Sidebar.swift)
- [x] Lazy-load fallback "Loading Swarm…" around the pane (App.tsx:4316) — built (SwarmView.swift)
API: swarmAction{list}; onSwarmsChanged (via useSwarms, App.tsx:3786)
Non-obvious (would be lost in a rewrite):
- Selecting a swarm does not unmount the session pane: it is display:none and marked inactive (App.tsx:4337), so terminals/chats stay alive.
- Opening any session, a remote workspace, or bots mode deselects the swarm (App.tsx:3637, App.tsx:3284, App.tsx:3859).
- Tab X only deselects when that swarm is the active one (App.tsx:4152); on an inactive swarm tab it does nothing.
- "New Swarm" is NOT gated on support in palette, project context menu, or New Session dialog; only the dock path is (App.tsx:4355). Unsupported then surfaces as an error inside the dialog after submit (main/index.ts:1684).
- A selected swarm that disappears from the list auto-deselects (App.tsx:3787).
- The list polls only while shell is in workspace mode + workspaces view (App.tsx:3786).

### Swarm data layer (hooks) — medium
Sources: swarm/use-swarms.ts, shared/swarm.ts, main/index.ts
Reached from: App.tsx:3786 (list), swarm/SwarmDockPane.tsx:56 (second, independent list), swarm/SwarmModePane.tsx:130 and swarm/SwarmDockPane.tsx:107 (detail)
Actions: none (no UI)
States:
- [x] List phases: disabled, loading_initial, ready, revalidating, stale_error (keeps cached rows), failed (swarm/use-swarms.ts:38) — built (Swarms.swift)
- [x] Detail phases: idle + same set (swarm/use-swarms.ts:206) — built (Swarms.swift)
- [x] App ignores the list error/phase; only the dock uses `loading_initial` (swarm/SwarmDockPane.tsx:155). No list error is shown anywhere in this area. — built (Swarms.swift)
API: swarmAction{list} (swarm/use-swarms.ts:132), swarmAction{get, swarmId, sinceSeq?} (swarm/use-swarms.ts:354), onSwarmsChanged (swarm/use-swarms.ts:163, swarm/use-swarms.ts:410), readSwarmScreenshot(path, swarmId) (swarm/use-swarms.ts:31)
Non-obvious (would be lost in a rewrite):
- Poll: list 3000 ms, detail 2000 ms (swarm/use-swarms.ts:12, swarm/use-swarms.ts:13); plus refresh on window focus (swarm/use-swarms.ts:174, swarm/use-swarms.ts:423) and when the session signature changes (swarm/use-swarms.ts:439).
- Session signature = id:status:pendingPermissions:pendingQuestions of the first 60 sessions only (swarm/SwarmModePane.tsx:121, swarm/SwarmDockPane.tsx:98).
- `swarm:changed` is sent only after a successful mutation made through this app (main/index.ts:1706). Changes by agents or the CLI arrive only by polling/focus/signature.
- Background refresh is skipped while one is in flight; generation counter drops stale replies (swarm/use-swarms.ts:127, swarm/use-swarms.ts:133, swarm/use-swarms.ts:346).
- BUG, do not port: applyDetail/applySwarms bump the generation without clearing `inFlight` (swarm/use-swarms.ts:331, swarm/use-swarms.ts:120), and the superseded request skips its own reset (swarm/use-swarms.ts:386, swarm/use-swarms.ts:145). If an event/mutation result lands during a poll, later background refreshes return early until a foreground refresh or effect restart. (By reading; not reproduced.)
- Incremental detail: background polls send `sinceSeq` = highest seen post seq once any post exists; posts merge by seq, screenshots by seq:path, everything else is replaced (swarm/use-swarms.ts:349, swarm/use-swarms.ts:215).
- BUG, do not port: the merged object omits `blackboard` (swarm/use-swarms.ts:242), so for a blackboard swarm with posts an incremental poll drops the graph and the panel can show "not initialized" until a full payload arrives. (By reading; not reproduced.)
- Some error strings are Chinese-only: unsupported, generic failure, missing detail (swarm/use-swarms.ts:17, swarm/use-swarms.ts:21, swarm/use-swarms.ts:361).
- Main-process duties native must reimplement: request validation and length limits, e.g. goal 65536, title 500, post/brief/hint 200000, member name 100, model 300 (shared/swarm.ts:467, shared/swarm.ts:517); timeouts 180 s for create/add/model/kill, 45 s otherwise (main/index.ts:1694); daemon error normalisation (shared/swarm.ts:559); runtime snapshot refresh after create/add/model/kill/archive/delete (main/rust-runtime.ts:1462).
- Screenshot read rules in main: absolute path <=4096 chars; png/jpg/jpeg/gif/webp/bmp; must be inside a known root (projects, session cwds, worktrees, daemon homes) or be listed in that swarm's detail; <=15 MB; returned as a data URL (main/index.ts:1729, main/index.ts:1736, main/index.ts:1755, main/index.ts:1774, main/index.ts:1806).

### Swarm workbench (SwarmModePane) — large
Sources: swarm/SwarmModePane.tsx, swarm/swarm.css
Reached from: App.tsx:4323, only when `activeSwarmId` resolves to a listed swarm
Actions:
- [x] "Back to sessions" arrow -> deselects swarm (swarm/SwarmModePane.tsx:294) — built (SwarmView.swift)
- [x] Click title -> inline edit; Enter or blur commits, Escape cancels; empty or unchanged = no-op (swarm/SwarmModePane.tsx:306, swarm/SwarmModePane.tsx:312, swarm/SwarmModePane.tsx:313, swarm/SwarmModePane.tsx:235) — built (SwarmView.swift)
- [x] View tabs: "Blackboard" (blackboard swarms only), "Overview", "Board" with post count (swarm/SwarmModePane.tsx:359, swarm/SwarmModePane.tsx:372, swarm/SwarmModePane.tsx:383) — built, the count is part of the tab
- [x] "Check Stall": non-blackboard + active only; posts to the board (`forcePost: true`) (swarm/SwarmModePane.tsx:402, swarm/SwarmModePane.tsx:193) — built (SwarmView.swift)
- [x] "+ Worker": non-blackboard; disabled when archived (swarm/SwarmModePane.tsx:415, swarm/SwarmModePane.tsx:420) — built (SwarmView.swift)
- [x] Toggle member inspector (swarm/SwarmModePane.tsx:426) — built, beside the board from 1080 points on, instead of it in a narrower pane; swarm.py
- [x] "Archive swarm": hidden once archived; NO confirmation (swarm/SwarmModePane.tsx:436) — built (SwarmView.swift)
- [x] "Delete swarm" -> confirm dialog (swarm/SwarmModePane.tsx:448) — built (SwarmView.swift)
- [x] Dismiss warning banner X (swarm/SwarmModePane.tsx:71) — built (SwarmView.swift)
States:
- [x] Loading "Loading swarm details…" (swarm/SwarmModePane.tsx:476); on initial failure the error alert and this spinner show together, no retry button (swarm/SwarmModePane.tsx:462) — built (SwarmView.swift)
- [x] "Action failed" alert: action error, else detail error; action error is not dismissible (swarm/SwarmModePane.tsx:462) — built (SwarmView.swift)
- [x] Warning banner, e.g. dirty worktree preserved on kill (swarm/SwarmModePane.tsx:469) — built (SwarmView.swift)
- [x] `actionBusy` disables stall/archive/delete (swarm/SwarmModePane.tsx:407, swarm/SwarmModePane.tsx:440, swarm/SwarmModePane.tsx:452) — built (SwarmView.swift)
- [-] Welcome hero with "New Swarm" (swarm/SwarmModePane.tsx:207): appears unreachable, App mounts the pane only with a validated id — dropped: unreachable in the old app
- [x] Header pills: workspace basename (full path tooltip), working/member count (swarm/SwarmModePane.tsx:333, swarm/SwarmModePane.tsx:338) — built, the folder's name before the counts, its path in the tooltip
API: swarmAction kinds check_stall (swarm/SwarmModePane.tsx:194), title (swarm/SwarmModePane.tsx:239), archive (swarm/SwarmModePane.tsx:255), delete (swarm/SwarmModePane.tsx:272), model (swarm/SwarmModePane.tsx:492), kill (swarm/SwarmModePane.tsx:500), post with author "user" (swarm/SwarmModePane.tsx:542), channel op create (swarm/SwarmModePane.tsx:555), add (swarm/SwarmModePane.tsx:590), blackboard_* (swarm/SwarmModePane.tsx:520)
Non-obvious (would be lost in a rewrite):
- Stall banner appears only when the report says NOT stalled; when stalled, the only feedback is the board post (swarm/SwarmModePane.tsx:183).
- Detail polling is active whenever a swarm id is set, regardless of whether the view is on screen (swarm/SwarmModePane.tsx:131).
- Changing swarm resets channel to "all", selected member to coordinator, edit mode, error, warning (swarm/SwarmModePane.tsx:142). Center tab is kept, except blackboard swarms force Blackboard and leaving one falls back to Overview (swarm/SwarmModePane.tsx:152).
- Clicking an unknown @mention falls back to the coordinator, else first member (swarm/SwarmModePane.tsx:160).
- Selecting any member opens the inspector (swarm/SwarmModePane.tsx:285). Roster highlights only while it is open (swarm/SwarmModePane.tsx:486).
- Roster hidden for blackboard swarms with no members (swarm/SwarmModePane.tsx:483). When shown, its own "+" is ungated: present for blackboard and archived swarms, unlike the header button (swarm/SwarmModePane.tsx:489).
- Title Enter has no IME guard (swarm/SwarmModePane.tsx:313). Whether unmounting on Enter/Escape also fires blur-commit: unverified.
- CSS-only: pencil on hover/focus (swarm/swarm.css:217, swarm/swarm.css:224); <=1120 px window narrows roster/inspector (swarm/swarm.css:1667); <=900 px stacks roster (max 220 px), center, inspector (380 px) vertically (swarm/swarm.css:1679). These use window width, not pane width.
- Pane widths: roster 232 (204–280), inspector clamp(340px, 34%, 520px); no drag resizing (swarm/swarm.css:349, swarm/swarm.css:1113).

### Delete Swarm dialog — small
Sources: swarm/SwarmModePane.tsx
Reached from: workbench header trash button
Actions:
- [x] "Cancel" / destructive "Delete" (swarm/SwarmModePane.tsx:614, swarm/SwarmModePane.tsx:621) — built (SwarmView.swift)
States:
- [x] Busy: spinner, buttons disabled, cannot dismiss (swarm/SwarmModePane.tsx:599) — built (SwarmView.swift)
- [x] On failure the dialog stays open and the error shows in the page alert behind it (swarm/SwarmModePane.tsx:279) — built (SwarmView.swift)
API: swarmAction{delete}
Non-obvious (would be lost in a rewrite):
- Uses returned list, else removes locally, then deselects the swarm (swarm/SwarmModePane.tsx:275)

### Roster — medium
Sources: swarm/SwarmRoster.tsx, swarm/swarm.css
Reached from: swarm/SwarmModePane.tsx:484; compact in swarm/SwarmDockPane.tsx:385
Actions:
- [x] "Add Worker" + in header, non-compact only (swarm/SwarmRoster.tsx:244) — built (SwarmView.swift)
- [x] Click member -> workbench opens inspector; dock opens the session (swarm/SwarmRoster.tsx:143, swarm/SwarmDockPane.tsx:196) — built (SwarmView.swift)
- [x] Model chip -> switch-model dialog; disabled when killed; coordinator allowed (swarm/SwarmRoster.tsx:180) — built (SwarmView.swift)
- [x] Kill (trash): workers only, not already killed (swarm/SwarmRoster.tsx:166) — built (SwarmView.swift)
States:
- [x] "No workers yet" (swarm/SwarmRoster.tsx:294); killed = dimmed + struck through (swarm/swarm.css:431, swarm/swarm.css:528) — built, unverified
- [x] Row badges: state dot + tooltip, "Coord" tag, red count of permissions+questions (workers only), share/branch badge with path tooltip, "any" wake badge, "#seq" last post (swarm/SwarmRoster.tsx:149, swarm/SwarmRoster.tsx:156, swarm/SwarmRoster.tsx:159, swarm/SwarmRoster.tsx:195, swarm/SwarmRoster.tsx:212, swarm/SwarmRoster.tsx:225) — built, a branch sign and the number of requests; wake mode and last post in the tooltip, for less noise; unverified
API: via props (model, kill)
Non-obvious (would be lost in a rewrite):
- Order: coordinator, then groups by groupName (first-seen order), then ungrouped (swarm/SwarmRoster.tsx:108, swarm/SwarmRoster.tsx:282)
- Header count excludes killed; "Workers" count includes them (swarm/SwarmRoster.tsx:251, swarm/SwarmRoster.tsx:279)
- Coordinator's pending permissions/questions are not badged (swarm/SwarmRoster.tsx:159)
- Chip shows only the part after the last "/" of the model id (swarm/SwarmRoster.tsx:66)
- CSS-only: kill button visible on row hover/focus-within (swarm/swarm.css:597, swarm/swarm.css:617); working dot pulses 1.9 s, off with reduced motion (swarm/swarm.css:486, swarm/swarm.css:512)

### Switch model dialog — medium
Sources: swarm/SwarmRoster.tsx, workspace/LaunchModelFields.tsx (shared component)
Reached from: roster model chip (swarm/SwarmRoster.tsx:302)
Actions:
- [x] Model + effort pickers, custom model ID text (swarm/SwarmRoster.tsx:442) — built (Runtime.swift)
- [x] Fallback when no catalog/loading/error: free-text model + effort Default/low/medium/high (swarm/SwarmRoster.tsx:462) — built (Runtime.swift)
- [x] "Reason (optional, posted on board)" (swarm/SwarmRoster.tsx:495) — built (SwarmForms.swift)
- [x] "Cancel" / "Switch model" (needs a model) (swarm/SwarmRoster.tsx:514, swarm/SwarmRoster.tsx:517) — built (SwarmForms.swift)
States:
- [x] Busy locks dismissal; inline error keeps dialog open (swarm/SwarmRoster.tsx:425, swarm/SwarmRoster.tsx:506); catalog retry via LaunchModelFields (swarm/SwarmRoster.tsx:450) — built (Runtime.swift)
API: getLaunchModels(agent, accountId) via useLaunchModels (workspace/LaunchModelFields.tsx:122); swarmAction{models, workspace} (swarm/SwarmRoster.tsx:379); swarmAction{model}
Non-obvious (would be lost in a rewrite):
- Launch catalog wins; swarm `models` catalog is the fallback; its errors are swallowed (swarm/SwarmRoster.tsx:403, swarm/SwarmRoster.tsx:397)
- Custom text overrides the selected model (swarm/SwarmRoster.tsx:405). Agent cannot be changed.
- OpenCode is not in the launch-catalog set, so it relies on the fallback (workspace/LaunchModelFields.tsx:15); LaunchModelFields also hides its catalog picker for opencode (workspace/LaunchModelFields.tsx:220), leaving only the custom ID field.

### Kill worker dialog — small
Sources: swarm/SwarmRoster.tsx
Reached from: roster trash (swarm/SwarmRoster.tsx:317)
Actions:
- [x] For share/branch workers: warning with the worktree path + checkbox "Force cleanup worktree even if dirty", default off (swarm/SwarmRoster.tsx:573, swarm/SwarmRoster.tsx:593) — built (SwarmView.swift)
- [x] "Cancel" / "Kill worker" (swarm/SwarmRoster.tsx:617, swarm/SwarmRoster.tsx:620) — built (SwarmView.swift)
States:
- [x] Busy locks dismissal; inline error (swarm/SwarmRoster.tsx:557, swarm/SwarmRoster.tsx:609) — built (SwarmView.swift)
API: swarmAction{kill, forceCleanupWorktree?}
Non-obvious (would be lost in a rewrite):
- Flag is sent only when checked (swarm/SwarmRoster.tsx:327); a warning in the result surfaces in the host's banner

### Overview + screenshot lightbox — medium
Sources: swarm/SwarmOverview.tsx, swarm/swarm.css
Reached from: swarm/SwarmModePane.tsx:529; compact in swarm/SwarmDockPane.tsx:336
Actions:
- [x] Bootstrapping note: "Board" and "Coordinator" buttons (swarm/SwarmOverview.tsx:183, swarm/SwarmOverview.tsx:186) — built (SwarmView.swift)
- [x] Member chip in a work group -> select member (swarm/SwarmOverview.tsx:222) — built (SwarmView.swift)
- [x] Screenshot card -> lightbox (swarm/SwarmOverview.tsx:280) — built (SwarmView.swift)
- [x] Lightbox "Previous"/"Next", wrap around, "n / total"; only if >1; buttons only, no arrow keys (swarm/SwarmOverview.tsx:331, swarm/SwarmOverview.tsx:340, swarm/SwarmOverview.tsx:355) — built (SwarmView.swift)
States:
- [x] "Coordinator is bootstrapping the swarm" when no threads and no tasks (swarm/SwarmOverview.tsx:157) — built (SwarmView.swift)
- [x] Screenshot section hidden if none (swarm/SwarmOverview.tsx:268) — built (SwarmView.swift)
API: readSwarmScreenshot
Non-obvious (would be lost in a rewrite):
- Goal title/line fall back to the swarm title/goal (swarm/SwarmOverview.tsx:169, swarm/SwarmOverview.tsx:172)
- Thread members are guessed: member or group name appears as a substring of thread id/title/goal/task text (swarm/SwarmOverview.tsx:71)
- Done box: last 3 posts of kind done or containing "[done]" by a related member or mentioning the thread; "@x [done]" prefix stripped (swarm/SwarmOverview.tsx:94, swarm/SwarmOverview.tsx:109, swarm/SwarmOverview.tsx:255)
- Screenshots: detail list first, then post attachments, deduped by seq:path; not re-sorted (swarm/SwarmOverview.tsx:128)
- Lightbox tracks an index, not an item, so a list change can shift the picture (swarm/SwarmOverview.tsx:154)
- Images try file:// first, then swap to the data URL; no broken-image state (swarm/SwarmOverview.tsx:29, swarm/SwarmOverview.tsx:47)

### Message board + composer — large
Sources: swarm/SwarmBoard.tsx, swarm/swarm.css
Reached from: swarm/SwarmModePane.tsx:535; compact in swarm/SwarmDockPane.tsx:344
Actions:
- [x] Channel pills: "All" + each unarchived channel; bar shown only if more than one channel (swarm/SwarmBoard.tsx:426, swarm/SwarmBoard.tsx:441, swarm/SwarmBoard.tsx:453) — built (SwarmView.swift)
- [x] "+ Channel" in the bar and "Channel" in the composer footer -> create dialog (swarm/SwarmBoard.tsx:472, swarm/SwarmBoard.tsx:657) — built (SwarmView.swift)
- [x] Post author click -> select member, if the author is a member (swarm/SwarmBoard.tsx:507) — built, swarm.py
- [x] Inline chips: @member selects member, @#channel switches channel, @all inert (swarm/SwarmBoard.tsx:159) — built, SwarmTests checks what becomes a link; clicking one is unverified
- [x] Attachment thumbnail -> single-image lightbox, no prev/next (swarm/SwarmBoard.tsx:544, swarm/SwarmBoard.tsx:688) — built (SwarmView.swift)
- [x] Composer textarea; Cmd/Ctrl+Enter or "Post" sends; plain Enter = newline (swarm/SwarmBoard.tsx:384, swarm/SwarmBoard.tsx:666) — built (SwarmView.swift)
- [x] "Mention" button inserts "@", with a leading space if needed (swarm/SwarmBoard.tsx:637) — built, swarm.py
- [x] @ autocomplete: Up/Down wrap, Enter/Tab accept, Escape dismiss, mouse-down accept (swarm/SwarmBoard.tsx:356, swarm/SwarmBoard.tsx:578) — built (SwarmPane.swift)
States:
- [x] Empty "No posts in #x yet. Mention @member to wake an agent." (swarm/SwarmBoard.tsx:485) — built, unverified
- [x] Sending: textarea + button disabled, spinner (swarm/SwarmBoard.tsx:611, swarm/SwarmBoard.tsx:668); inline post error (swarm/SwarmBoard.tsx:625) — built (SwarmView.swift)
- [x] Composer is not disabled for archived/completed swarms (no status check in file) — built (SwarmView.swift)
API: via props (post, channel create); readSwarmScreenshot
Non-obvious (would be lost in a rewrite):
- Feed jumps to the bottom whenever visible post count or channel changes, even if the user scrolled up (swarm/SwarmBoard.tsx:279)
- IME guard: all composer keys ignored while composing (swarm/SwarmBoard.tsx:354)
- With the mention menu open, Cmd/Ctrl+Enter still sends (swarm/SwarmBoard.tsx:370)
- Mention trigger: "@" at start or after whitespace, then optional # and [a-zA-Z0-9_-] only, so CJK never matches (swarm/SwarmBoard.tsx:57). Candidates: @all, non-killed members, unarchived channels; substring match (swarm/SwarmBoard.tsx:65)
- Any edit reopens a dismissed menu (swarm/SwarmBoard.tsx:615)
- Posting from "All" goes to #main (swarm/SwarmBoard.tsx:332); #main is synthesised if missing (swarm/SwarmBoard.tsx:257)
- Bodies are plain text with preserved whitespace, no markdown (swarm/swarm.css:958). No virtualisation; the whole history is rendered (swarm/SwarmBoard.tsx:496)
- Kind styling: brief/done/model/system badges + row tints (swarm/SwarmBoard.tsx:390, swarm/swarm.css:903)
- Error handling depends on host: workbench lets errors propagate, draft kept (swarm/SwarmModePane.tsx:540). BUG, do not port: dock catches them (swarm/SwarmDockPane.tsx:350), so the board thinks it succeeded and clears the draft (swarm/SwarmBoard.tsx:344)
- Draft is in memory; lost when switching view tab

### Create channel dialog — small
Sources: swarm/SwarmBoard.tsx
Reached from: board (swarm/SwarmBoard.tsx:678)
Actions:
- [x] Name (live "#normalised" preview), Topic (optional), "Cancel", "Create" (swarm/SwarmBoard.tsx:777, swarm/SwarmBoard.tsx:784, swarm/SwarmBoard.tsx:794, swarm/SwarmBoard.tsx:812) — built (SwarmForms.swift)
States:
- [x] Busy locks dismissal; inline error (swarm/SwarmBoard.tsx:761, swarm/SwarmBoard.tsx:802) — built (SwarmForms.swift)
API: swarmAction{channel, op: create}
Non-obvious (would be lost in a rewrite):
- Normalise: lowercase, strip leading #, others -> "-", trim "-" (swarm/SwarmBoard.tsx:735)
- On success switches to the new channel (swarm/SwarmBoard.tsx:684). In the dock a failure also closes and switches, because the error is swallowed (swarm/SwarmDockPane.tsx:366)

### Blackboard (Fact/Intent/Hint graph) — large
Sources: swarm/SwarmBlackboard.tsx, swarm/swarm.css
Reached from: swarm/SwarmModePane.tsx:511; compact in swarm/SwarmDockPane.tsx:319
Actions:
- [x] View switch "Graph" / "List"; default graph, list when compact (swarm/SwarmBlackboard.tsx:263, swarm/SwarmBlackboard.tsx:348, swarm/SwarmBlackboard.tsx:358) — built, swarm.py
- [x] "Pause" / "Resume" (swarm/SwarmBlackboard.tsx:372) — built (SwarmView.swift)
- [x] "Reason": disabled while a reason run is active (swarm/SwarmBlackboard.tsx:397) — built (SwarmView.swift)
- [x] "Complete" toggles an inline form: summary, "Cancel", "Mark Complete"; cites all facts (swarm/SwarmBlackboard.tsx:413, swarm/SwarmBlackboard.tsx:441, swarm/SwarmBlackboard.tsx:469) — built, "Finish the Search…"; swarm.py
- [x] Click node/card -> side inspector; X closes (swarm/SwarmBlackboard.tsx:545, swarm/SwarmBlackboard.tsx:570, swarm/SwarmBlackboard.tsx:606, swarm/SwarmBlackboard.tsx:639, swarm/SwarmBlackboard.tsx:684) — built (SwarmView.swift)
- [x] Intent: "Open Session" if it has one (swarm/SwarmBlackboard.tsx:708) — built (SwarmView.swift)
- [x] Intent open/running: conclusion text + "Conclude"; "Steer to Conclude" (running with session); "Abandon", no confirmation (swarm/SwarmBlackboard.tsx:734, swarm/SwarmBlackboard.tsx:758, swarm/SwarmBlackboard.tsx:776) — built (SwarmView.swift)
- [x] Fact: text + "Create Intent" branching from it (swarm/SwarmBlackboard.tsx:811) — built (SwarmView.swift)
- [x] Hint bar: Enter or "Send" (swarm/SwarmBlackboard.tsx:842) — built (SwarmView.swift)
States:
- [x] "Blackboard graph is not initialized yet." (swarm/SwarmBlackboard.tsx:274) — built (SwarmView.swift)
- [x] Status badge: Completed / Paused / Reasoning / Active (swarm/SwarmBlackboard.tsx:325); counts of facts, open/run/done intents, hints (swarm/SwarmBlackboard.tsx:334) — built, facts in the head, all counts in the tooltip; "Finished" for a completed one; unverified
- [x] Archived or completed hides controls, branch form, hint bar (swarm/SwarmBlackboard.tsx:370, swarm/SwarmBlackboard.tsx:799, swarm/SwarmBlackboard.tsx:841). Intent actions are hidden only when archived, so they remain on completed swarms (swarm/SwarmBlackboard.tsx:720) — built (SwarmView.swift)
- [x] One busy key disables all actions; no spinner (swarm/SwarmBlackboard.tsx:270) — built (SwarmView.swift)
API: swarmAction kinds blackboard_control op pause/resume/trigger_reason (swarm/SwarmBlackboard.tsx:379, swarm/SwarmBlackboard.tsx:404), blackboard_complete (swarm/SwarmBlackboard.tsx:467), blackboard_conclude, also with forcePrompt (swarm/SwarmBlackboard.tsx:743, swarm/SwarmBlackboard.tsx:765), blackboard_abandon (swarm/SwarmBlackboard.tsx:784), blackboard_intent (swarm/SwarmBlackboard.tsx:820), blackboard_hint (swarm/SwarmBlackboard.tsx:305)
Non-obvious (would be lost in a rewrite):
- Layout: columns by relaxed depth fact->intent->fact, passes capped so cycles terminate; columns vertically centred; node 196x68, gaps 56/20, padding 20, min canvas 420x220 (swarm/SwarmBlackboard.tsx:89, swarm/SwarmBlackboard.tsx:110, swarm/SwarmBlackboard.tsx:145, swarm/SwarmBlackboard.tsx:237)
- Graph scrolls only: no zoom, pan-drag, or keyboard focus on nodes (swarm/SwarmBlackboard.tsx:489, swarm/SwarmBlackboard.tsx:537)
- Fact f001 is styled as "Origin" (swarm/SwarmBlackboard.tsx:535); labels truncated to 26/22 chars (swarm/SwarmBlackboard.tsx:552, swarm/SwarmBlackboard.tsx:555)
- Edges: green concluded, dashed abandoned/failed (swarm/swarm.css:1481, swarm/swarm.css:1485)
- Explore config line appears only if exploreModel is set (swarm/SwarmBlackboard.tsx:433)
- BUG, do not port: both hosts swallow errors in onAction (swarm/SwarmModePane.tsx:517, swarm/SwarmDockPane.tsx:323), so drafts are cleared and the Complete form closes even on failure (swarm/SwarmBlackboard.tsx:290)
- Hint Enter has no IME guard: confirming a candidate can submit (swarm/SwarmBlackboard.tsx:847)
- Conclude/intent drafts are shared across nodes: text persists when another node is selected (swarm/SwarmBlackboard.tsx:266)
- `origin` and `reasons` history are in the data but never displayed (shared/swarm.ts:72)
- Compact: inspector drops below, max 240 px (swarm/swarm.css:1630)

### Member inspector — small (embeds ChatPane, another section)
Sources: swarm/SwarmMemberInspector.tsx
Reached from: swarm/SwarmModePane.tsx:570
Actions:
- [x] "Open full session in workspace" -> opens a session tab and leaves the swarm (swarm/SwarmMemberInspector.tsx:124, App.tsx:4331) — built (SwarmView.swift)
- [x] "Close inspector" (swarm/SwarmMemberInspector.tsx:135) — built (SwarmView.swift)
- [x] Full ChatPane for the member's session (swarm/SwarmMemberInspector.tsx:148) — built (SwarmView.swift)
States:
- [x] Header: dot, logo, @name, raw state, model, workspace basename (swarm/SwarmMemberInspector.tsx:99). State badge is untranslated. — built, the state translated
API: listSessions({ids:[sessionId], limit:1}) if the session is not in the snapshot (swarm/SwarmMemberInspector.tsx:47)
Non-obvious (would be lost in a rewrite):
- Session resolution: live snapshot -> fetched page -> synthetic structured session built from the member (working=running, killed=died, else idle) (swarm/SwarmMemberInspector.tsx:60)
- The fetch effect depends on the member object, which polling replaces, so it may repeat about every poll while the session is not live (swarm/SwarmMemberInspector.tsx:58; inferred)
- Fetch errors are silent (swarm/SwarmMemberInspector.tsx:54). ChatPane is keyed by session id, so switching members resets it (swarm/SwarmMemberInspector.tsx:149)

### Add Worker dialog — large
Sources: swarm/AddWorkerDialog.tsx; shared: model-sources/SourceSelector.tsx, workspace/LaunchModelFields.tsx
Reached from: swarm/SwarmModePane.tsx:582, swarm/SwarmDockPane.tsx:414
Actions:
- [x] "Roster Name", live "Normalized as @x" (swarm/AddWorkerDialog.tsx:260, swarm/AddWorkerDialog.tsx:267) — built (SwarmForms.swift)
- [-] "Workspace Mode": inherit / share / branch, default inherit (swarm/AddWorkerDialog.tsx:278) — dropped: "share" does exactly what "branch" does in the daemon (service.rs, one match arm); two names for one thing would mislead
- [x] "Brief" required (swarm/AddWorkerDialog.tsx:299) — built (SwarmForms.swift)
- [x] "Fork from member (optional)": non-killed members, default "Fresh session" (swarm/AddWorkerDialog.tsx:317) — built (SwarmForms.swift)
- [x] "Sharding": single / copies n (2–16, clamped) / tasks one per line (swarm/AddWorkerDialog.tsx:340, swarm/AddWorkerDialog.tsx:172, swarm/AddWorkerDialog.tsx:370) — built, up to 16 copies; separate task lists dropped by decision; unverified
- [x] "Subscribe Channels" toggle pills, main preselected (swarm/AddWorkerDialog.tsx:386) — built, every channel besides #main, which the daemon always adds; unverified
- [x] "Use Model Source" switch: SourceSelector vs account + model + effort + custom model (swarm/AddWorkerDialog.tsx:414, swarm/AddWorkerDialog.tsx:464) — built (Runtime.swift)
- [x] Agent: Codex, Claude Code, Antigravity (AGY), DeepSeek Harness, Pi, OpenCode (swarm/AddWorkerDialog.tsx:43); "Account" shown if any exist (swarm/AddWorkerDialog.tsx:445) — built (SwarmForms.swift)
- [x] "Cancel" / "Add Worker" (swarm/AddWorkerDialog.tsx:507, swarm/AddWorkerDialog.tsx:510) — built (SwarmForms.swift)
States:
- [x] Submit needs a valid name, a brief, tasks if sharding by tasks, a route if using a source (swarm/AddWorkerDialog.tsx:175) — built (SwarmForms.swift)
- [x] Invalid names disable submit without explanation: empty, "all", or starting with "coordinator" (swarm/AddWorkerDialog.tsx:161) — built (SwarmForms.swift)
- [x] Busy locks dismissal; inline error (swarm/AddWorkerDialog.tsx:241, swarm/AddWorkerDialog.tsx:499) — built (SwarmForms.swift)
API: swarmAction{add}; getLaunchModels via useLaunchModels (swarm/AddWorkerDialog.tsx:147); useModelSources only while open with sources on (swarm/AddWorkerDialog.tsx:124)
Non-obvious (would be lost in a rewrite):
- Name: lowercase, others -> "-", must start alphanumeric, max 24 (swarm/AddWorkerDialog.tsx:56)
- Defaults come from the coordinator's agent/account/model/effort (swarm/AddWorkerDialog.tsx:86, swarm/AddWorkerDialog.tsx:114)
- Stays mounted, so after cancel name/brief/tasks/custom model persist; agent/model/effort/channels reset on open, and also mid-edit if the coordinator's model/effort changes (swarm/AddWorkerDialog.tsx:131). After success workspace mode, custom model, and source choice persist (swarm/AddWorkerDialog.tsx:227)
- Changing agent clears model/effort but not custom model (swarm/AddWorkerDialog.tsx:429)
- DeepSeek maps to codex when using a source, for both the picker and the submitted agent (swarm/AddWorkerDialog.tsx:52, swarm/AddWorkerDialog.tsx:207)
- Accounts derived from model sources/API profiles are excluded (swarm/AddWorkerDialog.tsx:95)
- Source launch sends sourceId/routeId/revision/model (swarm/AddWorkerDialog.tsx:213)

### New Swarm dialog — large
Sources: swarm/NewSwarmDialog.tsx (same shared components)
Reached from: App.tsx:4450
Actions:
- [x] Mode cards "Collaborative (Swarm)" / "Blackboard (Cairn)" (swarm/NewSwarmDialog.tsx:243, swarm/NewSwarmDialog.tsx:265) — built (SwarmForms.swift)
- [x] "Goal" required (swarm/NewSwarmDialog.tsx:292); "Title (optional)" (swarm/NewSwarmDialog.tsx:344) — built (SwarmForms.swift)
- [x] "Workspace" list + "Custom workspace path…" text field; no folder picker (swarm/NewSwarmDialog.tsx:355, swarm/NewSwarmDialog.tsx:373) — built (SwarmForms.swift)
- [x] Runtime box ("Coordinator Runtime" / "Reason Runtime"): model source switch, agent, account, model/effort (swarm/NewSwarmDialog.tsx:391, swarm/NewSwarmDialog.tsx:447) — built (SwarmForms.swift)
- [x] Collaborative: "Auto Stall Monitor" (default on), initial coordinator prompt (swarm/NewSwarmDialog.tsx:534, swarm/NewSwarmDialog.tsx:552) — built, "First instruction"; unverified
- [x] Blackboard: Origin, one initial Hint, "Bootstrap" (default on), "Max Concurrency" 1–6 (default 3), Explore agent ("Same as Reason"), Explore model (swarm/NewSwarmDialog.tsx:305, swarm/NewSwarmDialog.tsx:569, swarm/NewSwarmDialog.tsx:583, swarm/NewSwarmDialog.tsx:600, swarm/NewSwarmDialog.tsx:620) — built (SwarmForms.swift)
- [x] "Cancel" / "Launch Swarm" (swarm/NewSwarmDialog.tsx:640, swarm/NewSwarmDialog.tsx:643) — built (SwarmForms.swift)
States:
- [x] Submit needs goal, workspace, and a route if using a source (swarm/NewSwarmDialog.tsx:162) — built (SwarmForms.swift)
- [x] Busy locks dismissal; inline error (swarm/NewSwarmDialog.tsx:224, swarm/NewSwarmDialog.tsx:632) — built (SwarmForms.swift)
API: swarmAction{create} (App.tsx:4458); getLaunchModels; modelSourceAction via useModelSources (swarm/NewSwarmDialog.tsx:112)
Non-obvious (would be lost in a rewrite):
- BUG, port once: Origin and Hint render twice in blackboard mode with duplicate ids, bound to the same state (swarm/NewSwarmDialog.tsx:305, swarm/NewSwarmDialog.tsx:408)
- Unmounted on close, so nothing persists after cancel (App.tsx:4448)
- Initial workspace not in the known list goes to the custom field (swarm/NewSwarmDialog.tsx:119); otherwise first known workspace
- Resolved catalog model overwrites the current one here, unlike Add Worker, which keeps the current one (swarm/NewSwarmDialog.tsx:152, swarm/AddWorkerDialog.tsx:153)
- On success: applies the returned list, or prepends the new swarm, or refreshes; then opens it (App.tsx:4458)

### Swarm dock pane (compact, in the context dock) — medium
Sources: swarm/SwarmDockPane.tsx, swarm/swarm.css
Reached from: workspace/ContextDock.tsx:76 (lazy; stays mounted once visited; interval polling stops while hidden, focus/signature refresh continues)
Actions:
- [-] Tabs "Graph" (blackboard only), "Overview", "Board" + count, "Roster" + count (swarm/SwarmDockPane.tsx:206) — dropped: the dock's pane is part of Details
- [-] Swarm select, shown if >1 swarm; includes archived (swarm/SwarmDockPane.tsx:256) — dropped: the dock's pane is part of Details
- [-] "Add Worker" +: hidden for blackboard; disabled when archived or detail not loaded (swarm/SwarmDockPane.tsx:271) — dropped: the dock's pane is part of Details
- [-] "Open Swarm in workspace" (swarm/SwarmDockPane.tsx:283) — dropped: the dock's pane is part of Details
- [-] Empty state "New Swarm", prefilled with this workspace (swarm/SwarmDockPane.tsx:180) — dropped: the dock's pane is part of Details
- [-] Dismiss warning (swarm/SwarmDockPane.tsx:304) — dropped: the dock's pane is part of Details
States:
- [-] "Swarm unavailable" when unsupported (swarm/SwarmDockPane.tsx:138); "Loading Swarms…" (swarm/SwarmDockPane.tsx:155); "No active Swarm" with CLI hint (swarm/SwarmDockPane.tsx:166); detail loading (swarm/SwarmDockPane.tsx:311); error alert (swarm/SwarmDockPane.tsx:297) — dropped: the dock's pane is part of Details
- [-] A failed list load falls through to "No active Swarm" with no error shown (swarm/SwarmDockPane.tsx:166) — dropped: the dock's pane is part of Details
API: swarmAction kinds list, get, post (swarm/SwarmDockPane.tsx:354), channel (swarm/SwarmDockPane.tsx:370), model (swarm/SwarmDockPane.tsx:394), kill (swarm/SwarmDockPane.tsx:402), add (swarm/SwarmDockPane.tsx:422), blackboard_* (swarm/SwarmDockPane.tsx:326)
Non-obvious (would be lost in a rewrite):
- Default swarm: coordinated by this session -> active in same workspace -> any in same workspace -> any active -> first (swarm/SwarmDockPane.tsx:60). Path compare ignores case, slash direction, trailing slash (swarm/SwarmDockPane.tsx:28)
- Once chosen, the selection sticks even if the session changes, until that swarm vanishes (swarm/SwarmDockPane.tsx:87)
- Selecting a member opens its session, not an inspector (swarm/SwarmDockPane.tsx:196)
- No rename, archive, delete, or stall check here

## 1.11 Dead screens (no importer): decide revive or drop

### Orchestration pane (Runs) — large — no importer (removed in commit c698ed0c; test/desktop-shell-structure.test.ts:57 asserts App does not mount it)
Sources: OrchestrationPane.tsx, orchestration-utils.ts, orchestration-launch.ts, styles.css
Reached from: nobody
Actions:
- [-] Header: "Project", "Worker" agent (codex/claude/agy/deepseek/opencode/pi), "Account" (hidden for deepseek), "Templates", "New goal" (OrchestrationPane.tsx:512, OrchestrationPane.tsx:201) — dropped: dead orchestration screens
- [-] Run list: select a run; collapse/expand (OrchestrationPane.tsx:515, OrchestrationPane.tsx:518) — dropped: dead orchestration screens
- [-] Run: "Save template" (has tasks), "Add task" (active, automation not running), "Mark complete" (active; disabled if any execution pending), "Abandon" (confirm), "Delete record" (non-active; NO confirm) (OrchestrationPane.tsx:519, OrchestrationPane.tsx:520, OrchestrationPane.tsx:524, OrchestrationPane.tsx:525, OrchestrationPane.tsx:526) — dropped: dead orchestration screens
- [-] "Run DAG automatically": permanently disabled when capability `orchestration.dag` is present; otherwise start / "Pause automation" (OrchestrationPane.tsx:521, OrchestrationPane.tsx:200) — dropped: dead orchestration screens
- [-] Views "Board" / "DAG" / "Timeline" (OrchestrationPane.tsx:528) — dropped: dead orchestration screens
- [-] Task card: Details, Start (ready), Retry (failed, not pending), Open session, Stop (dispatched), Mark done / Mark failed (OrchestrationPane.tsx:477, OrchestrationPane.tsx:478, OrchestrationPane.tsx:479, OrchestrationPane.tsx:480, OrchestrationPane.tsx:481, OrchestrationPane.tsx:482) — dropped: dead orchestration screens
- [-] Gates: option buttons or free-text decision (max 20000) (OrchestrationPane.tsx:489, OrchestrationPane.tsx:50) — dropped: dead orchestration screens
- [-] Worktrees: "Run agent", "Inspect", "Safe cleanup" (only after inspection says safe_to_clean/equivalent), View all / Show more (OrchestrationPane.tsx:550) — dropped: dead orchestration screens
- [-] Timeline: click a task title -> details; "Show more" (OrchestrationPane.tsx:546) — dropped: dead orchestration screens
States:
- [-] Empty: no runs (OrchestrationPane.tsx:515), no DAG nodes (OrchestrationPane.tsx:543), no events (OrchestrationPane.tsx:546), no run selected (OrchestrationPane.tsx:551), empty column (OrchestrationPane.tsx:539) — dropped: dead orchestration screens
- [-] "Orchestration action failed" alert (OrchestrationPane.tsx:513); unknown-execution notice (orchestration-utils.ts:129) — dropped: dead orchestration screens
API: orchestrationAction(method, params) with graph.create, task.create, task.retry, worker.start, worker.stop, automation.start, automation.pause, run.complete, run.abandon, run.delete, worktree.inspect, worktree.cleanup (OrchestrationPane.tsx:251); getOrchestrationTask (OrchestrationPane.tsx:264); getOrchestrationRunTasks (OrchestrationPane.tsx:363); saveWorkflowTemplate (OrchestrationPane.tsx:365); deleteWorkflowTemplate (OrchestrationPane.tsx:411); resolveGate (OrchestrationPane.tsx:336); settleOrchestrationDispatch (OrchestrationPane.tsx:460)
Non-obvious (would be lost in a rewrite):
- Of those 7 preload methods only getOrchestrationTask has another renderer caller (workspace/ContextDock.tsx:57). So gates, templates, and manual delivery have no renderer UI today.
- operationId is reused when the same action is retried with an identical payload, for idempotency (OrchestrationPane.tsx:232)
- One global busy lock; gates have their own per-gate lock (OrchestrationPane.tsx:239, OrchestrationPane.tsx:331)
- Truncated tasks are re-fetched in full, stale replies dropped, refreshed when updatedAt changes (OrchestrationPane.tsx:256, OrchestrationPane.tsx:274)
- Paging: worktrees 12 (5 attention previews), board column 8, timeline 120, dependency options 80 (OrchestrationPane.tsx:35, OrchestrationPane.tsx:36, OrchestrationPane.tsx:37, OrchestrationPane.tsx:38, OrchestrationPane.tsx:39)
- Sorting: active runs first, then recent (orchestration-utils.ts:84); worktrees urgent, open, closed (orchestration-utils.ts:46); board column derivation (orchestration-utils.ts:93)
- Run list auto-collapses at window <=1349 px (OrchestrationPane.tsx:34, OrchestrationPane.tsx:218)
- Worker start always uses a new worktree, structured, standard approval (orchestration-launch.ts:27)

### Orchestration dialogs (9) — medium — dead with the pane
Sources: OrchestrationPane.tsx
Reached from: Orchestration pane only
Actions:
- [-] Task details: spec, result, Start/Retry/Open session/Mark done/Mark failed/Close (OrchestrationPane.tsx:553) — dropped: dead orchestration screens
- [-] Workflow templates library: "Use template", "Delete", "Close"; previews 4 nodes (OrchestrationPane.tsx:574) — dropped: dead orchestration screens
- [-] Delete template confirm; cancel returns to the library (OrchestrationPane.tsx:592) — dropped: dead orchestration screens
- [-] Save template: name max 120, description max 500 (OrchestrationPane.tsx:601) — dropped: dead orchestration screens
- [-] Run from template: objective max 20000 (OrchestrationPane.tsx:610) — dropped: dead orchestration screens
- [-] Abandon run confirm (OrchestrationPane.tsx:619) — dropped: dead orchestration screens
- [-] Manual delivery done/failed: summary required (OrchestrationPane.tsx:628) — dropped: dead orchestration screens
- [-] Create goal graph: objective, one task per line (max 200 tasks, 2000 chars each, chained sequentially), up to 5 skills (OrchestrationPane.tsx:638, OrchestrationPane.tsx:299, OrchestrationPane.tsx:230) — dropped: dead orchestration screens
- [-] Add task: title 2000, spec 20000, skills, searchable dependency checkboxes (OrchestrationPane.tsx:651) — dropped: dead orchestration screens
States:
- [-] Each has an inline error alert; most lock dismissal while busy (OrchestrationPane.tsx:601); full-task loading spinner (OrchestrationPane.tsx:560) — dropped: dead orchestration screens
API: as in the pane
Non-obvious (would be lost in a rewrite):
- Live task updates are merged over the fetched full spec/result so truncated previews never overwrite them (OrchestrationPane.tsx:432)

### Run graph (DAG canvas) — large — dead with the pane
Sources: RunGraph.tsx, run-graph-projection.ts, styles.css
Reached from: OrchestrationPane.tsx:543 only
Actions:
- [-] Drag to pan; scroll pans; Ctrl/Cmd+scroll or pinch zooms at the cursor; double-click background fits (RunGraph.tsx:586, RunGraph.tsx:565, RunGraph.tsx:904) — dropped: dead orchestration screens
- [-] Keys + / = , - , 0, F (RunGraph.tsx:609) — dropped: dead orchestration screens
- [-] Node click selects and opens details; a parallel group expands (RunGraph.tsx:937) — dropped: dead orchestration screens
- [-] Minimap click/drag recentres (RunGraph.tsx:859) — dropped: dead orchestration screens
- [-] "Current revision" / "Full history", "Collapse parallel groups", "Lineage", "Focus two dependency levels" / "Show full graph" (RunGraph.tsx:995, RunGraph.tsx:996, RunGraph.tsx:999, RunGraph.tsx:1000, RunGraph.tsx:1001) — dropped: dead orchestration screens
- [-] Zoom out, % (reset), zoom in, fit (RunGraph.tsx:1004, RunGraph.tsx:1006, RunGraph.tsx:1008, RunGraph.tsx:1010) — dropped: dead orchestration screens
- [-] Overview navigator: previous/next, "View task", "Zoom in to interact" (RunGraph.tsx:955) — dropped: dead orchestration screens
States:
- [-] "No nodes in the current revision" (RunGraph.tsx:908); hidden-history count (RunGraph.tsx:989); 8 node states (RunGraph.tsx:344) — dropped: dead orchestration screens
API: none
Non-obvious (would be lost in a rewrite):
- Overview mode (dots) when >240 nodes and zoom <0.14 (RunGraph.tsx:626); offscreen nodes culled (RunGraph.tsx:652)
- Zoom 0.001–2.2; first fit is clamped to 0.8–1 and focuses the active, then ready, then root task (RunGraph.tsx:20, RunGraph.tsx:518, RunGraph.tsx:405)
- Refits on layout/size change only until the user moves the view (RunGraph.tsx:525)
- Groups 3+ tasks with identical dependencies and successors (run-graph-projection.ts:18); superseded nodes hidden by default (run-graph-projection.ts:80)
- Transforms coalesced to one per frame (RunGraph.tsx:462)
- Legend hidden at <=1180 px (styles.css:1125)

# 2. localStorage / sessionStorage

No sessionStorage, no IndexedDB. One cookie, `sidebar_state`, is written and never read (components/ui/sidebar.tsx:29, 121); drop it. All keys live in Chromium's Local Storage inside the Electron user-data folder, so they must be exported by the last Electron release (or read from its LevelDB) before Electron goes.

Migrate = yes means the user would lose something not stored elsewhere; optional means a preference that is quick to set again.

| Key | Shape | Purpose | Migrate |
|---|---|---|---|
| `prospero.language` | `zh` or `en`, default zh (locale.tsx:47-52) | UI language | yes |
| `prospero.openSessions` | string[] of session ids (App.tsx:247) | open tabs and order | yes, although the daemon's workspaceTabs also holds them |
| `prospero.activeSession` | session id (App.tsx:248) | selected tab | optional |
| `prospero.activeView` | view name, legacy names map to workspaces (App.tsx:249, 381) | last view | optional |
| `prospero.shellMode` | `workspace` or `bots` (App.tsx:250) | last mode | optional |
| `prospero.workspaceFocus` | `true` / `false` (App.tsx:251) | focus mode | no |
| `prospero.activeRemoteWorkspace` | remote workspace id (App.tsx:3278-3299) | selected remote workspace | optional |
| `prospero.workspace.expandedProjects` | string[] of project paths (workspace-sidebar-state.ts:4) | expanded projects | optional |
| `prospero.sidebarOpen` | boolean string (App.tsx:238) | sidebar open | no |
| `prospero.sidebarWidth` | number (components/ui/sidebar.tsx:31) | sidebar width | optional |
| `prospero.contextDock.v1` | `{version:1,width,autoWidth,sessions:[{id,state:{tabs,active,visible,tabOrder?}}]}`, 100 sessions (workspace/dock-state.ts:4-6) | dock tabs per session, dock width | optional |
| `prospero.dockShells.v1` | `{version:1,entries:[cwd,sessionId][]}`, 32 (workspace/shell-session.ts:4-28) | which shell session backs the dock terminal per folder | yes, otherwise running shells are orphaned and new ones start |
| `prospero.remoteWorkspaceSelection.v1` | `{version:1,entries:[{workspaceId,sessionId}]}`, 64 (remote-workspaces/remote-workspace-state.ts:5-50) | last shell per remote workspace | optional |
| `prospero.session.launch-preferences` | `{agent,kinds:{agent:kind}}` (workspace/session-launch-preferences.ts:3-23) | New session defaults | optional |
| `prospero.newSession.modelSource` | `{sourceId,routeId,credentialId?,agent?}` (model-sources/source-state.ts:101-115) | last API route | optional |
| `prospero.terminal.mouse-mode` and `prospero.terminal.mouse-mode:<sessionId>` | `selection` or `application` (workspace/TerminalMouseToggle.tsx:5-14) | text selection versus app mouse; per-session keys are never cleaned up | optional, global key only |
| `prospero.chatDrafts` | `[{sessionId,text,updatedAt}]`, 40 entries, 7 days (chat-events.ts:36) | unsent messages | yes |
| `prospero.conversationFontSize` | number 13-24, default 16 (chat/display.ts:4-9) | chat text size | yes |
| `prospero.botSessionId` | session id (workspace/session-presentation.tsx:63) | pre-Bots-mode main bot session | no if Bots mode is always on |
| `prospero.botChatViewMode.v2` | `messages`, `qa`, `timeline` (ChatPane.tsx:848) | bot chat view | optional |
| `prospero.reminders.done.v1` | string[] of `sessionId/lineIndex` (bots/ReminderSidebar.tsx:20) | ticked to-dos | yes, exists nowhere else |
| `prospero.reminders.claimed.v1` | same (bots/ReminderSidebar.tsx:21) | to-dos moved to My actions | yes, exists nowhere else |
| `prospero.appearance.tint` | `crystal`, `mist`, `quartz` (design-system/appearance.ts:3-6) | tint | only if the native app keeps tints |
| `prospero.appearance.material` | `glass`, `solid` (design-system/appearance.ts:4-7) | material | only if kept |
| `prospero.accountUsage.v1` | `{accounts,savedAt}` (account-usage-cache.ts:3) | usage cache, 60 s | no |
| `prospero.run-task-view` | view name (OrchestrationPane.tsx:43, 508) | dead screen | no |

Files beside localStorage that hold user data
- `desktop.json`: all DesktopSettings, plain JSON, read in place (main/state-store.ts:447).
- `remote-hosts.json`: tokens and client key pairs, encrypted with Electron safeStorage. Must be migrated; on-disk key details are unverified (main/remote-host-store.ts:104-113).
- `remote-workspaces.json`: plain JSON; ids are a hash of host and folder, keep the algorithm (main/remote-workspaces.ts:16-19, 77-99).
- `bot-work-v1.json`: bot jobs and their results, which are not in the parent transcript (main/bot-work.ts:71, 100).
- `reminder-projects.json`: only read by the app (main/reminder-dispatch.ts:8, 25-41).
- Browser cookies in partition `persist:prospero-browser`; moving logins to another engine is unverified (main/browser-manager.ts:31).
- `desktop.log`, runtime-switch file, window state: no migration.

# 3. Keyboard shortcuts and context menus

Global, from the menu bar (main/application-menu.ts:21-84), handled in App.tsx:4158-4195

| Keys | Action |
|---|---|
| Cmd+, | Settings |
| Cmd+N | New session; new thread in Bots mode |
| Cmd+P | Quick open (see the double handler note above) |
| Cmd+W | Close tab; hides the swarm pane if one is open |
| Shift+Cmd+W | Close window |
| Shift+Cmd+F | Find in project |
| Cmd+K | Command palette |
| Cmd+B | Toggle sidebar |
| Alt+Cmd+F | Focus mode |
| Shift+Cmd+B | Built-in browser |
| Cmd+[ and Cmd+] | Back, Forward |
| Shift+Cmd+[ and ], Ctrl+Shift+Tab and Ctrl+Tab | Previous, next tab (wraps) |
| Cmd+1 to 8, Cmd+9 | Tab n, last tab |
| Cmd+0, +, - | Zoom reset, in, out (Electron zoom roles; scales the whole UI, so a native text-size equivalent is needed) |
| standard | Edit menu, Hide, Quit, Services, Window menu, full screen; dev builds only: Reload, DevTools |

Rules: menu actions are ignored while a dialog is open (App.tsx:4160); key repeat is ignored for N, W, K, B, P, F and comma (App.tsx:4186-4195); page-level handlers ignore text fields (workspace-sidebar-state.ts:62-92), but the menu route still works from them; focus mode also works inside the terminal (workspace-sidebar-state.ts:94-120). Alt+Left/Right navigation is Windows-only.

Shell and chat
- Tab strip: Left/Right, Home, End, Delete, Shift+Cmd+Left/Right reorder, Esc cancels a drag (components/TabStrip.tsx:195-217).
- Sidebar resize handle: Left/Right, Home, End, Esc (components/ui/sidebar.tsx:425-439).
- Composer: Enter, Shift+Enter; Up/Down/Enter/Esc in `$` suggestions.
- Conversation rail: Up, Down, Home, End.
- Palette: Up, Down, Enter, Esc. Rename dialogs: Enter.

Context menus: shell
- Session row (App.tsx:541-593): Mark as read / unread, Rename, Branch chat (or Select chat to branch…), Copy session configuration, Pin / Unpin, Archive / Resume, Reveal in Finder, Stop current turn (only while active).
- Project row (App.tsx:1503-1538): New session, New Swarm, Reveal in Finder, Open in Terminal, Edit name, Pin workspace / Unpin, Remove from list.
- Terminal: Copy, Paste, each enabled by state (main/index.ts:1195-1201).

### Workspace, terminal, dock, tools

Keys:
- ⌘⇧F, ⌘⇧B, ⌘P — workspace/WorkspacePane.tsx:323-339. On Mac the menu items replay these keys (App.tsx:4162-4168); menu commands are ignored while a dialog is open (App.tsx:4160)
- ⌥⌘F focus mode — menu (main/application-menu.ts:61, App.tsx:4169) and native/ghostty/ghostty.mm:467
- Native terminal: ⌘C ⌘V ⌘A ⌘F ⌘⇧F ⌥⌘F, Shift+Enter — native/ghostty/ghostty.mm:458-470, native/ghostty/config:37-41
- xterm: ⌘C, ⌘V, Shift+Insert, ⌘F, ⌘A, ⌘K clear, ⌘←/↑ line start, ⌘→/↓ line end, ⌘⌫, ⌘⌦, ⌥←/→ word — TerminalPane.tsx:94-125, 640-649
- Find bars: Enter, Shift+Enter, Esc — NativeTerminalPane.tsx:528-532, TerminalPane.tsx:1188-1192
- Dock resizer: workspace/WorkspacePane.tsx:475-491. Splitter: workspace/WorkspacePane.tsx:629-645
- Tab strips: ←/→/Home/End select, ⌘⇧←/→ move, Delete closes, Esc cancels a drag — components/TabStrip.tsx:166, 197-214
- Editor ⌘S — project-tools/FilePreview.tsx:233-244, project-tools/MonacoCodeEditor.tsx:67-74
- Explorer keys — project-tools/FileExplorer.tsx:43, 62-68. Quick Open — project-tools/QuickOpenDialog.tsx:92-99

Menus:
- Session "⋯" (workspace/SessionToolbar.tsx:53-66), in order: path/agent label (topbar only); Split sessions; Enable application mouse interaction / Restore local text selection (pty, xterm only); Open in external terminal; Release terminal control; Request terminal control; Take over terminal control; Reconnect terminal; Reveal in Finder; Archive session / Resume session
- Explorer row (project-tools/FileExplorer.tsx:46-51): New file, New folder (folders only); Copy relative path; Rename; Move to trash (last two disabled for symlinks)
- Terminal: Copy, Paste (native/ghostty/ghostty.mm:406-414, main/index.ts:1195-1201)
- Dock "+": all nine tools (workspace/ContextTabs.tsx:29)
- Tab strip "All tabs" overflow list (components/TabStrip.tsx:230)
- Agy model cascade (workspace/AgyModelPicker.tsx:280-474)

### Accounts, settings, remote

Keyboard:
- [x] Settings tabs: Up/Down/Left/Right wrap, Home, End (settings/SettingsNav.tsx:21-27; settings/settings-state.ts:13-20) — built, shell.py
- [x] Interface font: Enter saves (settings/SettingsPane.tsx:176); terminal font and size: Enter blurs and saves, IME-safe (settings/SettingsPane.tsx:193,196) — built (Settings.swift)
- [x] Model catalog: Esc closes list; Up/Down/Home/End move (accounts/ModelCatalogPicker.tsx:85-88,93-99) — built, see 788
- [x] Onboarding: Enter in search is swallowed; Enter in manual ID adds the model (model-sources/SourceOnboardingModels.tsx:72,81) — built, Return in the search does nothing; Return in the ID field adds; unverified
- [x] Workspace location: Left/Right/Home/End (remote-workspaces/AddWorkspaceDialog.tsx:104-110) — built, one list instead of two buttons (NewSession.swift)
- [x] Remote shell tabs: Left/Right/Home/End (remote-workspaces/RemoteWorkspacePane.tsx:120-126) — built (MainMenu.swift)
- [x] Remote workspace rename: Enter, IME-safe (remote-workspaces/RemoteWorkspaceList.tsx:59) — built (AppModel.swift)
- [x] Remote terminal: Cmd+C copies the selection (Ctrl+C still goes to the shell), Cmd+V and Shift+Insert paste, Cmd+A selects all (remote-workspaces/RemoteTerminal.tsx:143-152; terminal-clipboard.ts:3-12) — built, unverified
- [x] Forms submit on Enter: create account, edit account, source editors, pairing import (accounts/AccountCreateForm.tsx:41; accounts/AccountEditDialog.tsx:88; model-sources/SourceDialogs.tsx:40; RemoteHostsPane.tsx:86) — built (Providers.swift, Computers.swift)
- [x] Cmd+, opens Settings (main/application-menu.ts:26) — built (MainMenu.swift)

Menus:
- [x] Remote workspace context menu: "Open remote workspace", "New remote Shell", "Rename", "Remove from list" (remote-workspaces/RemoteWorkspaceList.tsx:49-54) — built (Sidebar.swift)
- [x] Remote terminal context menu (native): Copy (enabled with a selection), Paste (enabled when input is allowed) (main/index.ts:1195-1201) — built, unverified
- [x] Sidebar workspace menu, sort part: "Sort by" > "Recent", "Name" (App.tsx:2022-2044); its other entries belong to the sidebar section — built (Sidebar.swift)
- [x] Menu bar (tray) menu, Chinese only: 打开 Prospero, 启动 daemon, 重启 daemon (if managed or running), 退出 (main/index.ts:600-612) — built (Attention.swift)

### Bots

- Escape, roster search: clear (bots/BotRoster.tsx:34)
- Escape, chat list search: clear and close (bots/BotConversationList.tsx:189)
- Escape, Find in chat: clear and close (ChatPane.tsx:1757-1759)
- Enter, hero composer: send; Shift+Enter newline; ignored during IME composition (bots/BotsModePane.tsx:581-586)
- Enter, add memory: save; ignored during IME composition (bots/BotMemoryPanel.tsx:231-236)
- App shortcut "n" and the new-session menu command create a bot thread in bots mode (App.tsx:3968-3973, :4172-4173)
- Menu, roster row "...": "New chat", "Configure Bot" (bots/BotRoster.tsx:82-85). It is the only dropdown menu here; no context menus

### Swarm

- Board composer: Cmd/Ctrl+Enter send; with mention menu: Up, Down, Enter, Tab, Escape; IME-guarded. swarm/SwarmBoard.tsx:353
- Workbench title: Enter commit, Escape cancel; no IME guard. swarm/SwarmModePane.tsx:313
- Blackboard hint: Enter send (not Shift+Enter); no IME guard. swarm/SwarmBlackboard.tsx:847
- Run graph (dead): + = - 0 F. RunGraph.tsx:609
- Context/dropdown menus: none in swarm, OrchestrationPane, or RunGraph. The @mention popup (swarm/SwarmBoard.tsx:563) is the only custom menu; other choosers are native selects. The project context menu's "New Swarm" is at App.tsx:1510 (full menu: Shell section).
- No global shortcut for New Swarm found in this area.

# 4. Chat timeline specifics

What the current daemon path delivers
- Records become events in timelineEvent (timeline-controller.ts:200-227). It produces only: user.message (with attachment names), assistant.text, reasoning, tool.start / tool.end, permission.request, question.request, subagent.started, turn.end, agent.error.
- The renderer can also draw permission.auto, subagent.updated, trajectory.record and activity.group (ChatPane.tsx:891-901). The first three come only from the legacy event stream. activity.group is built by chatDisplayItems in conversation mode, which nothing calls (chat/display.ts:11-28; only ChatPane.tsx:922 uses it, for trajectory). Dead.
- timelineEvent sets no `diff`, no `diffs` and no `outputTokens`. So from the code, "Turn changes", tool and permission diffs and token counts never appear with the current daemon. Not checked at runtime. The protocol has room for them (`diff` on tool records, `diffs` on turn_end; packages/protocol/src/rust-daemon.ts:47); at least the Pi engine fills them (apps/daemon-rs/src/agent/pi.rs:936-947, 1138), OpenCode sends none (apps/daemon-rs/src/agent/opencode.rs:712, 781), other engines unverified. The renderer's mapper drops them, so a native client can read them from the record directly.
- A record's text is a preview; `truncated` adds "Read full content" (timeline-controller.ts:201; ChatPane.tsx:912).

Loading and streaming
- Pages of 40 records (timeline-controller.ts:13). A turn cut by a page edge is completed with up to 8 extra pages in each direction (timeline-controller.ts:8, 110-150). A page over 1 MiB is rejected (timeline-controller.ts:99-108).
- Streaming is polling: ask for changes since a sequence number, then either reload the latest page or look up the changed records, 40 at a time (timeline-controller.ts:157-198). Next request after 32 ms with changes, 20 ms after a held long poll, else 500 ms; failures back off to 8 s, and the error shows after the second one (timeline-controller.ts:9-12, 191-195).
- `resyncRequired` reloads the current page (timeline-controller.ts:167). A record is replaced only by a higher revision (timeline-controller.ts:184).
- Scrolling away from the end freezes the view: no new page loads until "Jump to latest" (timeline-controller.ts:60-66; ChatPane.tsx:1369-1371). "At the end" means within 48 px (chat-events.ts:34, 289).
- The last 24 sessions keep their page in memory for instant switching (use-paged-timeline.ts:5-29).
- At most 4 requests run and 128 wait (request-queue.ts:7-11).
- Legacy reducer, only if the old stream is kept: text merges by textId or msgId with a `replace` flag, reasoning by msgId, tools by callId keeping the original tool name, subagents by id, trajectory by recordId; turn.end closes text and reasoning (chat-events.ts:393-542). 2,000 items, compacted to 1,800, up to 512 active ones protected (chat-events.ts:35, 44-45, 544-567).

Turn grouping (chat/conversation-turns.ts:53-127)
- Everything up to turn.end is one turn: user messages, process, outcomes, final answer.
- The final answer is the last text marked final_answer; for a finished turn without one, the last non-commentary text (lines 99-102). The paged mapper marks every other message as commentary (timeline-controller.ts:203).
- Outcomes stay visible outside the process: final answer, errors, failed tools, open permissions and questions, active or failed subagents (lines 104-114).
- Turn-level diffs are authoritative, even if empty; diffs in permission previews are proposals and never count (lines 115-121).
- The process is open while running and folds itself on completion; a manual toggle counts only for that phase (chat/ConversationTurn.tsx:92-97).
- Finished turns are cached by identity, so streaming redraws only the active turn (chat/conversation-turns.ts:59-84).

Windowing
- Not virtualized: at most 120 turns are mounted (chat-events.ts:33), and off-screen ones are skipped with `content-visibility` (components/ui/message-scroller.tsx:74; chat/ConversationTurn.tsx:15-18). Native needs cell reuse with variable heights and a stable position when older pages are added.

Markdown (chat/MarkdownContent.tsx)
- [x] GitHub flavour: tables in a horizontal scroll area, task lists, strikethrough, autolinks, footnotes (lines 55, 240) — built, footnotes at the place they are written; wide tables scroll sideways; rich.py, unit tests
- [x] Math with KaTeX; `\(..\)` and `\[..\]` are converted, but not inside code (chat/markdown.ts:3-14) — built, drawn natively with SwiftMath (MIT) and Latin Modern Math; not in code; rich.py, unit tests
- [x] `:emoji:` shortcodes (line 55) — built, names of Unicode and the common GitHub ones; unit test
- [x] Highlighting for the highlight.js common set plus dockerfile, toml and zig; never guessed when no language is given (lines 43-59) — built (ChatText.swift)
- [x] Code block header with language and Copy; 36rem maximum height (lines 65-75; styles.css:1539-1541) — built (ChatText.swift)
- [x] Images are links with an icon, never loaded (lines 233-239) — built (ChatText.swift)
- [x] Raw HTML is dropped (line 248) — built, known web tags are dropped, br breaks the line, <T> of a program stays; rich.py, unit test
- [x] Links to files in the project open at their line; other links open externally; unsafe ones become plain text (lines 227-232) — built (ChatView.swift)
- [x] Terminal control codes are removed first (line 265) — built (ChatText.swift)
- Mermaid: no support anywhere (no match in apps/desktop/src).
- Streaming: re-rendered at most every 65 ms (line 21, 77-134). From 400 characters the text is split at the last safe blank line, outside code and math, and only the tail is parsed again (lines 156-211). Footnotes and link definitions disable the split (line 158).

Attachments
- Sent images appear as name and type only, no thumbnail (ChatPane.tsx:884-888). The daemon offers `chat.attachment-previews.v1` (apps/daemon-rs/src/server.rs:4916); the desktop renderer does not use it.

Approvals and questions
- Replies are `reject`, `always` (Allow for session) and `once`, sent as permission.respond (ChatPane.tsx:125-143).
- question.respond carries values per question id, or `cancelled` (ChatPane.tsx:93-104).
- A card is resolved when the record says so (timeline-controller.ts:237-238), so answers given on another device close it here.

Commands and mentions
- The chat composer has no slash commands and no @ mentions, only `$skill`, matched at the cursor's end of text after a space or at the start (ChatPane.tsx:1441), after 160 ms (ChatPane.tsx:1458). A slash command typed here is sent as plain text; whether an engine interprets it is unverified.
- `/swarm` exists only in the command palette. The swarm board has its own @ mentions, and the main bot understands `/status` (see those sections).

# 5. Localization

- Two languages, Chinese (default) and English, chosen in Settings and never from the system language (locale.tsx:47-52). The menu bar follows through setMenuLanguage.
- No catalog: strings are inline pairs, `t("中文", "English")`. Dynamic strings use template literals in both. `status()` adds a 28-entry status dictionary.
- Roughly 2,480 `t()` calls with a literal first argument, about 1,940 distinct Chinese strings (counted by script; calls that take variables are missed). By area: root files incl. App/Chat/Terminal 873, bots 447, swarm 221, workspace 207, model-sources 175, accounts 155, project-tools 131, settings 106, remote-workspaces 71, browser 38, chat 24, shell 21, other 9.
- Strings outside `t()`: prompt presets and errors in `{zh, en}` objects (bots, swarm, orchestration-utils), and Chinese-only text in timeline-controller.ts:195, workspace-session-pager.ts, request-queue.ts, terminal-input-buffer.ts, bots/use-bots.ts and the statusLabel fallback in state.ts:139-144.
- The main process adds its own: menu bar item and system notifications are Chinese-only, IPC errors often "中文 / English" in one string.
- Some Chinese text is protocol, not UI: reminder titles and headings, the background-task prefix, Feishu headers, "请仅逐字复述下方提醒" (bots/bot-helpers.ts:79-90; bots/BotTasksPanel.tsx:358). Never localize those.
- Suggestion: extract the pairs by script into a String Catalog with Chinese as source language.

# 6. Size and build order

| Section | Size | Depends on |
|---|---|---|
| Boot, window, shell, menu bar | medium | daemon client, snapshot store |
| Workspace sidebar | large | snapshot, session queries, orchestration worktree assets |
| Tabs | medium | snapshot, workspaceTabs |
| New session dialog | large | accounts, model sources, remote workspaces |
| Command palette, Quick open | small | sidebar data, project tools |
| Rename / archive / link dialogs | small | sidebar |
| Notices and toasts | small | shell |
| Chat pane + timeline | large | paged timeline client, Markdown, model switcher |
| Workbench, session layout, split, dock | large | tabs, terminal |
| Native terminal | large (started in apps/mac) | terminal stream |
| Read-only and legacy terminal viewer | medium natively | Ghostty snapshot replay |
| Files, search, Git, Quick open | medium | daemon fs/git routes for projects without sessions |
| Editor, preview, diff | large | replacement for Monaco |
| Built-in browser | large | engine decision |
| Agents: accounts, API profiles, model sources | large | daemon account and source actions |
| Settings, diagnostics | medium | settings store |
| Skills, remote computers, mobile pairing, relay | medium | daemon, SSH/remote layer |
| Remote workspaces | medium | remote layer, terminal |
| Bots mode, all panels | large | chat pane, model fields, bot-work queue |
| Work reminders and delegation | large | bots, paged timeline |
| Swarm mode, all panels | large | chat pane, model fields |
| Orchestration, run graph | large | dead today; build only if revived |

Suggested order

0. Decisions first: browser engine (WKWebView has no CDP), editor component, revive or drop orchestration, tints/materials.
1. Foundation: daemon client and lifecycle, snapshot + patches, settings store, string catalog, theme, toasts. Ship a localStorage export in an Electron release now, because users must run it before the switch.
2. Move the main-process services that are not UI: bot-work queue, browser bridge, remote hosts/SSH, project-tools for projects without sessions, notifications, snapshot of accounts. These block later screens and are easy to miss in a renderer inventory.
3. Window, menu bar, sidebar, tabs, dialogs, command palette.
4. Terminal: finish Ghostty, control states, read-only viewer, session toolbar, split view, dock shell. First internally usable build.
5. Agents (accounts, sources, model fields), then New session.
6. Chat timeline, composer, approvals, model switching.
7. Project tools: files, search, Git, then editor and diff.
8. Settings, diagnostics, skills, mobile pairing, remote computers and workspaces.
9. Browser.
10. Swarm, then Bots with reminders (both embed the chat pane).
11. Parity pass over this list, migration test, delete Electron.

# 7. Dead, obsolete, Windows-only and support files

### Shell and chat

- No importer: OrchestrationPane.tsx, rust/session-page.ts. env.d.ts is types only.
- Dead branches: the New session dialog's `botMode` (App.tsx:797, 3777-3778); the chat Goal button (ChatPane.tsx:1331, 1881); activity.group rendering (ChatPane.tsx:891). Never filled on the current daemon path: turn, tool and permission diffs, token counts, permission.auto, trajectory.record (timeline-controller.ts:200-227).
- preload methods with no renderer caller: killSession, readClipboard. Used only by the dead orchestration pane: orchestrationAction, resolveGate, getOrchestrationRunTasks, settleOrchestrationDispatch, saveWorkflowTemplate, deleteWorkflowTemplate.
- Effectively legacy: getSessionView / cancelSessionView for chat (Rust sessions are paged).
- Windows-only: app-shell/WindowsTitlebar.tsx, openWindowMenu.
- Support files without their own UI: components/ui/* (shadcn primitives; map to AppKit controls), lib/native-overlay.ts, terminal-view-state.ts (terminal phase), terminal-bytes.ts, chat/markdown.ts (math delimiters, link checks), chat/result-files.ts and chat/file-references.ts (file links in answers), project-tools/tool-state.ts, project-tools/ProjectFileIcon.tsx.

### Workspace

- No importer: none found. Every component in this area has one
- SessionToolbar's `variant` prop is never passed by anyone (grep for variant="topbar" / "pane"); drop it
- Windows-only, drop: Ctrl+Shift+C/V/F and Ctrl shortcut variants (TerminalPane.tsx:94-125, workspace/WorkspacePane.tsx:325)
- Obsolete in native: hiding the terminal behind dialogs with a placeholder (NativeTerminalPane.tsx:304-323, 556-591). Protects: dialogs must appear above the terminal and focus must return to it afterwards (NativeTerminalPane.tsx:324-332)
- Obsolete in native: hiding the page behind overlays (browser/BuiltInBrowserPane.tsx:110-139, 487-491). Protects: approval dialogs stay visible
- Obsolete in native: focus hand-back to the web page (main/threaded-ghostty.ts:135-154). Protects: keys typed into a newly opened dialog are not lost
- Obsolete in native: xterm wheel refit (TerminalPane.tsx:672-687), WebGL→DOM fallback (TerminalPane.tsx:483-491), terminal-utf8.ts
- terminal-stream-controller.ts is also imported by main/native-ghostty.ts:19: it is the live protocol client, port it rather than drop it
- Support files without UI:
  - terminal-session-cache.ts: in-memory screens for legacy sessions, 8 entries
  - terminal-cache-scheduler.ts: writes that cache when idle
  - terminal-resize.ts: merges resizes, one in flight
  - terminal-text.ts: strips control codes, also used by chat (ChatPane.tsx:42)
  - terminal-clipboard.ts: escapes pasted paths, reads images
  - deferred-request.ts: 150 ms debounce (App.tsx:1158)
  - request-queue.ts: 4 concurrent, 128 waiting (page-request.ts:4)
  - workspace/session-tab-labels.ts: adds " · N" to duplicate names
  - workspace/chat-branch.ts: reasons branching is disabled
  - workspace/session-status.ts: status colour and animation
  - workspace/use-session-unread.ts: marks background completions unread, clears on window focus

### Accounts, settings, remote

No importer / unused (checked by grep over src, tests excluded):
- AddWorkspaceDialog wrapper: App imports that file only for WorkspacePicker (App.tsx:304-306; remote-workspaces/AddWorkspaceDialog.tsx:138-147). Possibly dead
- createApi and accountCreateApiInput: no caller, so no UI creates standalone API profiles any more (accounts/use-account-actions.ts:124-128; accounts/account-form-actions.ts:23-32)
- sourceRouteAgent (model-sources/source-state.ts:60), AttentionFilter (attention/attention-state.ts:5), SettingsPane's onOpenAccounts prop (settings/SettingsPane.tsx:23): declared only
- agent.account.credential.set: allowed in main, never sent by the renderer (main/index.ts:69)
- CSS without users: .provider-strip/.provider-card (accounts/accounts.css:28-33), .account-create-tabs (accounts/accounts.css:23-25), .model-source-bound-toggle (model-sources/model-sources.css:61)
Windows-only, drop:
- "Full access" setting and its restart/rollback path (settings/SettingsPane.tsx:233-235; main/index.ts:1895-1909); ConPTY chip in Settings (settings/SettingsPane.tsx:218); ConPTY/Session Host checks (ManagementPanes.tsx:243-244); PowerShell sample text in the terminal preview (settings/SettingsPane.tsx:198); setTitleBarOverlay (main/index.ts:411-417)
Obsolete in native:
- "Daemon backend" selector: protects nothing today, legacy is unavailable (main/index.ts:226)
- preload mirroring native appearance into DOM datasets, starting opaque to avoid a transparent flash (preload/index.ts:6-18). Keep: no flash at launch, live reaction to accessibility changes
- "Error invoking remote method" prefix stripping (state.ts:104-107). Keep: clean error text
- Capability/`typeof window.prospero.x` checks guard old preload builds; the daemon capability checks must stay
- forced-colors CSS (settings/settings.css:64,86-90): Windows high contrast
Main-process confirmations are Chinese only (delete account, revoke device, rotate relay key, clear logs, tray, system notification): localise in native.
Support files without UI:
- shared/model-sources.ts: validates model-source requests/results and in-session switch input
- shared/account-features.ts: schema checks for catalog and config requests/results
- shared/account-capabilities.ts: engine and capability inference per account
- shared/remote-workspaces.ts: remote path validation and cwd normalisation
- shared/window-appearance.ts: vibrancy vs accessibility decision
- shared/desktop-settings.ts: whitelist + validation of settings patches
- settings/settings-state.ts: tab order, validators, serialised save queue
- accounts/account-request-state.ts: request gate, env parser, create+login flow
- model-sources/source-requests.ts: request coalescing

### Accounts, settings, remote: remaining UI copy (helper text, aria labels, fallback errors not quoted above; verbatim English)
- "Add subscription account" (accounts/AccountCreateForm.tsx:40)
- "Manage official subscription sign-ins and API model sources separately." (accounts/AccountsPane.tsx:47)
- "Management dimension" (accounts/AccountsPane.tsx:49)
- "Filter subscriptions" (accounts/AccountsPane.tsx:65)
- "Edit independent proxy, environment variables, and startup settings for this account." (accounts/AdvancedConfigEditor.tsx:147)
- "Default model ID for new sessions; leave empty to use the CLI default." (accounts/AdvancedConfigEditor.tsx:168)
- "Injects HTTPS_PROXY / HTTP_PROXY / ALL_PROXY exclusively for this subscription account." (accounts/AdvancedConfigEditor.tsx:183)
- "One KEY=VALUE per line. Applied only to CLI sessions and login for this subscription account." (accounts/AdvancedConfigEditor.tsx:190)
- "Advanced configuration source" (accounts/AdvancedConfigEditor.tsx:196)
- "Account action failed" (accounts/use-account-actions.ts:105)
- "Unable to save API profile" (accounts/use-account-actions.ts:126)
- "API profile saved" (accounts/use-account-actions.ts:127)
- "Unable to save the API profile. Check the configuration and retry." (accounts/use-account-actions.ts:128)
- "Catalogs are fetched using the current connection and credential. New models inherit reported parameters; existing configurations are preserved. Unknown values can be entered manually." (model-sources/ModelSourcesPane.tsx:65)
- "Grouped by protocol and normalized URL. Migration requires confirmation. Account IDs, history and original credentials are retained, so independent profiles can be restored." (model-sources/ModelSourcesPane.tsx:82)
- "Share connections and credentials; choose an agent by model." (model-sources/ModelSourcesPane.tsx:134)
- "Only unreferenced sources can be deleted. Disable sources that still have historical bindings." (model-sources/ModelSourcesPane.tsx:141)
- `Remove credential ${credential.name}` (model-sources/ModelSourcesPane.tsx:144)
- "Pinned credential versions for existing sessions are retained." (model-sources/ModelSourcesPane.tsx:144)
- "Existing sessions and their pinned versions are retained." (model-sources/ModelSourcesPane.tsx:147)
- "Account IDs and history are retained. Connection edits do not rewrite pinned versions." (model-sources/ModelSourcesPane.tsx:151)
- "Restore pre-migration account bindings while retaining sources, IDs and sessions. Restore is rejected if original credentials changed externally." (model-sources/ModelSourcesPane.tsx:151)
- "Connect models" (model-sources/SourceOnboardingModels.tsx:64)
- "Connect and choose models" (model-sources/SourceOnboardingModels.tsx:65)
- "Only reads the catalog, without inference requests. Reported parameters are filled in; unknown values and models can be entered manually." (model-sources/SourceOnboardingModels.tsx:70)
- "The Chat Completions engine requires both limits, so neither is applied yet. Fill in both using provider documentation to apply them." (model-sources/SourceOnboardingModels.tsx:87)
- "Selected models are enabled when saved and become available for new sessions." (model-sources/SourceOnboardingModels.tsx:91)
- "Connection and model changes apply to new source sessions. Existing session bindings stay unchanged." (model-sources/SourceDialogs.tsx:39)
- "Unsaved inputs will be cleared. Saved sources are unchanged." (model-sources/SourceDialogs.tsx:45)
- "Settings categories" (settings/SettingsNav.tsx:18)
- "Settings categories" (settings/SettingsNav.tsx:19)
- "Daemon action failed" (settings/SettingsPane.tsx:121)
- "Unable to read relay status" (settings/SettingsPane.tsx:126)
- "Relay action failed" (settings/SettingsPane.tsx:137)
- "Startup behavior and language for this device." (settings/SettingsPane.tsx:150)
- "Start the session service when Prospero opens." (settings/SettingsPane.tsx:151)
- "Keep Prospero running after you close its window." (settings/SettingsPane.tsx:152)
- "Open Prospero automatically after signing in." (settings/SettingsPane.tsx:153)
- "Your language choice is saved on this device." (settings/SettingsPane.tsx:154)
- "Adjust your theme and reading experience." (settings/SettingsPane.tsx:161)
- "Applies immediately to the sidebar, panels, and window." (settings/SettingsPane.tsx:162)
- "Choose the Material Design 3 glass backdrop tint and accent." (settings/SettingsPane.tsx:165)
- "Enable frosted floating glass islands; turn off for matte M3 surfaces." (settings/SettingsPane.tsx:172)
- "Leave empty for system default. Saves on Enter or blur." (settings/SettingsPane.tsx:175)
- "Applies to all conversations and saves immediately." (settings/SettingsPane.tsx:178)
- "Conversation text preview" (settings/SettingsPane.tsx:185)
- "Clear text, comfortable reading." (settings/SettingsPane.tsx:186)
- "The interface follows system preferences for reduced motion, high contrast, and reduced transparency." (settings/SettingsPane.tsx:189)
- "Press Enter or move focus away to save and apply terminal appearance." (settings/SettingsPane.tsx:191)
- "Separate fallback font families with commas." (settings/SettingsPane.tsx:192)
- "Font preview: Workspace · Session history · Running" (settings/SettingsPane.tsx:198)
- "Local service, direct connection interface, and runtime permissions." (settings/SettingsPane.tsx:200)
- "Currently forced by the PROSPERO_BACKEND environment variable." (settings/SettingsPane.tsx:201)
- `Currently running ${backendLabel(runtimeSwitch.backend)}. The Legacy Node backend is deprecated and unavailable in Rust-only builds.` (settings/SettingsPane.tsx:201)
- `Currently running ${backendLabel(runtimeSwitch.backend)}. Switching relaunches the app.` (settings/SettingsPane.tsx:201)
- "Legacy Node backend is deprecated and unavailable in Rust-only builds" (settings/SettingsPane.tsx:202)
- "Runtime status" (settings/SettingsPane.tsx:212)
- "Not running" (settings/SettingsPane.tsx:221)
- "Currently running as administrator. Turning off safely restarts with standard access." (settings/SettingsPane.tsx:233)
- "Run the daemon through Windows UAC. Newly launched agents inherit administrator access." (settings/SettingsPane.tsx:233)
- "Daemons started by an external service manager can be restarted here; stop them from their original launcher." (settings/SettingsPane.tsx:236)
- "An optional self-hosted relay for public access." (settings/SettingsPane.tsx:238)
- "No address configured" (settings/SettingsPane.tsx:239)
- "Choose Enable to apply changes. Leave blank for the default URL." (settings/SettingsPane.tsx:243)
- "All devices must pair again. You will be asked to confirm first." (settings/SettingsPane.tsx:250)
- "Pair a phone to inspect sessions, answer questions and manage agents on this computer." (ManagementPanes.tsx:96)
- "Pair a device with this computer" (ManagementPanes.tsx:150)
- "New device pairing information" (ManagementPanes.tsx:157)
- "Inspect daemon, relay, and terminal logs when needed. Sensitive tokens are redacted before writing." (ManagementPanes.tsx:265)
- "Runtime acceptance status" (ManagementPanes.tsx:265)
- "Unable to reveal skill" (SkillsPane.tsx:87)
- "Inspect project, user, and plugin skills available to agents in this workspace." (SkillsPane.tsx:143)
- `Show ${skill.name} SKILL.md in the file manager` (SkillsPane.tsx:186)
- "Try a shorter query or clear the filter." (SkillsPane.tsx:200)
- "Add a SKILL.md under the project, user, or plugin skill directories." (SkillsPane.tsx:200)
- "Connect to another computer over LAN or relay and use its agent CLI in an interactive Shell." (RemoteHostsPane.tsx:81)
- "Generate a pairing code under Mobile → Pair a device with this computer on another computer and paste it here. Run codex, claude or another CLI in its Shell." (RemoteHostsPane.tsx:85)
- "Remote working directory" (RemoteHostsPane.tsx:101)
- "Workspace name" (remote-workspaces/RemoteWorkspaceList.tsx:59)
- "Remote Shells in this directory" (remote-workspaces/RemoteWorkspacePane.tsx:119)
- "The Shell runs in this directory on the remote computer. Enter codex, claude, or project commands. Switching workspaces keeps remote processes running." (remote-workspaces/RemoteWorkspacePane.tsx:143)
- "Remote Shell terminal" (remote-workspaces/RemoteTerminal.tsx:192)
- "Filter folders in this directory" (remote-workspaces/AddWorkspaceDialog.tsx:124)
- "Choose a folder on this computer or a remote computer." (remote-workspaces/AddWorkspaceDialog.tsx:143)
- "Use the provider's documented limits. Empty or unknown values are unverified. Engine support is shown after saving." (ModelCapabilitiesFields.tsx:20)
- "Enter values documented for this model, separated by commas. Empty means unknown; choose the default effort in advanced configuration." (ModelCapabilitiesFields.tsx:36)

### Bots

- Components with no importer: none; every component in bots/ is imported.
- API without UI: botWork `limit` (main/bot-work.ts:222; no renderer caller), so parallelism stays at 5 unless the file is edited; botAction `thread.adopt`, `memory.read`, `memory.write` (shared/bots.ts:79, :94-95; no caller in bots/ or App.tsx).
- Pause, resume and retry for jobs have no buttons, only typed phrases.
- Windows-only: nothing in bots/. `isManagedBotWorkspacePath` accepts "\" as well as "/" (shared/bots.ts:142): Windows-only, drop the backslash.
- Obsolete in native: IPC sender check on `bots:work` (main/index.ts:1640); protects against foreign frames, no visible behaviour.
- Obsolete in native: `content-visibility` on chat rows (components/ui/message-scroller.tsx:74); protects scroll speed in long chats, so native needs view recycling.
- Obsolete in native: `typeof window.prospero?.x` guards (bots/use-bots.ts:6, :75).
- Support files without UI:
  - bots/use-bots.ts: action wrapper that throws on failure, and the catalog state
  - bots/bot-helpers.ts: time, title and task-prompt helpers, full update payload
  - bots/reminder-items.ts: reminder parser and reader
  - shared/bots.ts: request/response validation, managed workspace path test
  - shared/bot-work.ts: job types and the phrase router
  - shared/reminder-dispatch.ts: destination suggestion and default mode
  - main/bot-work.ts: the job queue
  - main/reminder-dispatch.ts: destination list, dispatch validation, worker brief
- Existing tests to reuse as a spec: test/bot-work.test.ts, test/bots-mode.test.tsx, test/bot-dialogs.test.tsx (under apps/desktop; not read in full).

### Swarm and orchestration

- No importer: OrchestrationPane.tsx (and, through it, RunGraph.tsx, run-graph-projection.ts, orchestration-utils.ts, orchestration-launch.ts).
- Likely unreachable: workbench welcome hero (swarm/SwarmModePane.tsx:207).
- SwarmAction kinds never sent by this UI: overview_set, read, wait, status, blackboard_graph, blackboard_fact; blackboard_control op update_config; channel ops list/subscribe/unsubscribe/archive (declared shared/swarm.ts:231, shared/swarm.ts:12, shared/swarm.ts:7).
- Windows-only: none in the slice. Backslash handling in path helpers is harmless (swarm/SwarmModePane.tsx:49, swarm/SwarmDockPane.tsx:28).
- Obsolete in native: file:// first, then data URL over IPC (swarm/SwarmOverview.tsx:29, swarm/SwarmBoard.tsx:117). Protects: thumbnails render, and only authorised paths are read. Keep the authorisation rules.
- Obsolete in native: stripping "Error invoking remote method" from messages (state.ts:104). Protects: clean error text.
- Unused CSS (no user in swarm/*.tsx): .swarm-live-counters (swarm/swarm.css:254), .swarm-member-meta (swarm/swarm.css:532), .swarm-member-actions (swarm/swarm.css:590).
- Support files without UI: swarm/use-swarms.ts (polling + reducers), shared/swarm.ts (types + validation), run-graph-projection.ts (history filter, grouping, neighbourhood), orchestration-utils.ts (sorting, board states), orchestration-launch.ts (launch params).
- Shared components used here, inventoried in other sections: ChatPane, SourceSelector, LaunchModelFields, AgentLogo.
