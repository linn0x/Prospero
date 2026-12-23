# Native macOS parity: Electron main process

> The Electron app was removed from the tree. Paths under `apps/desktop` refer to commit `26512c96`;
> read them with `git show 26512c96:apps/desktop/<path>`.

Inventory of what the Electron main process does, so nothing is lost when it is deleted.
Source state: `d949abdd` plus the untracked `apps/mac`. Read from source only; nothing was run.

Citations: `file:line` with no directory means `apps/desktop/src/main/`. `P:` = `apps/desktop/src/preload/index.ts`,
`R:` = `apps/desktop/src/renderer/src/`, `S:` = `apps/desktop/src/shared/`, `D:` = `apps/daemon-rs/src/`.
All daemon routes named here were checked against the router in `D:server.rs:426-692`.
"unverified" means not confirmed in code or by a test.

`<rustHome>` = `$PROSPERO_RUST_HOME` or `~/Library/Application Support/Prospero Rust` (`index.ts:90`).
`<daemonDir>` = `<rustHome>/daemon`. `<userData>` = `<rustHome>/electron` (`index.ts:107-111`).

Note on paths: `/_prospero/control/*` is the old Node daemon's API. No such route exists in the Rust daemon.
`RustRuntime.request` (`rust-runtime.ts:1223-1960`) translates those paths into `/v1/*`. Swift should call `/v1/*` directly.

## 0. Findings that change the plan

1. **Two stores can only be read by Electron.** Remote host pairings are encrypted with Electron `safeStorage`, and about 25 UI
   preferences plus unsent chat drafts live in Chromium localStorage. Decide before deleting Electron: ship one last Electron
   build that exports both, or accept re-pairing and lost drafts. See section 3.
2. **Browser automation cannot reach full parity on public WKWebView API.** Network telemetry and opening DevTools have no public
   equivalent; the accessibility tree, trusted input and console are workarounds. See section 4.
3. **File and Git tools work without a session only because Electron has its own Node implementation.** The daemon's routes are all
   under `/v1/sessions/{id}/...`. All-files listing and side-by-side diff contents have no daemon route at all.
4. **The bot work queue runs in the Electron main process**, not in the daemon. It stops when the app quits.
5. **Remote hosts use NaCl box (XSalsa20-Poly1305).** CryptoKit does not provide it, and the daemon only has the server side of the handshake.
6. Open decision: `apps/mac/README.md` says "no ... web views", while `docs/native-mac-plan.md` includes the built-in browser.

## 1. Preload methods

Home values: `daemon as is` (Swift calls an existing endpoint), `move into daemon` (needs an additive daemon change),
`Swift` (app-local logic), `drop` (no capability is lost; the note names the replacement or reason).
"local" = no daemon call. SID = session id.

### 1.1 Native terminal

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `nativeTerminal.available` | Checks addon loaded and Rust backend (`index.ts:1214`) | local | drop | libghostty is linked in. `PROSPERO_NATIVE_GHOSTTY=0` kill switch goes too |
| `nativeTerminal.open` | Creates NSView surface, attaches stream (`index.ts:1220`, `threaded-ghostty.ts:81`) | GET `/v1/health`, GET `/v1/terminals/{id}/stream-capabilities`, WS `/v1/terminals/{id}/stream`, GET `/v1/terminals/{id}/snapshot` | Swift | Font family list parsing, size 8-40 (settings allow 48), Shift+Enter keybinds; see 2.4 |
| `nativeTerminal.update` | Bounds, visible, focus, preserveGrid (`index.ts:1233`) | local | Swift | Hidden 30 s suspends the stream; 34 ms handover on switch; preserve grid while syncing |
| `nativeTerminal.close` | Destroys surface (`index.ts:1258`) | local | Swift | Must not close the daemon terminal |
| `nativeTerminal.action` | acquire / takeover / release input lease (`index.ts:1264`, `native-ghostty.ts:936`) | WS frames on the same stream | Swift | Wanted control survives suspend and reconnect |
| `nativeTerminal.search` | Ghostty binding `search:<text>` (`native-ghostty.ts:177`) | local | Swift | 4096-byte limit |
| `nativeTerminal.searchStep` | `navigate_search:next/previous`, `end_search` (`native-ghostty.ts:184`) | local | Swift | "false" means no matches, not failure |
| `nativeTerminal.inputText` | Types text as if entered (`native-ghostty.ts:193`) | WS input | Swift | 8192 bytes, no NUL, only while controller |
| `nativeTerminal.subscribeState` | connected / syncing / controller / readOnly / exited | local | Swift | Drives the read-only banner |
| `nativeTerminal.subscribeError` | Error text per surface | local | Swift | "busy" and "queue full" notices shown once, not per key |
| `nativeTerminal.subscribeShortcut` | toggle-focus, project-search, terminal-search, paste-image | local | Swift | Use the menu and responder chain |
| `nativeTerminal.subscribeFocus` | First responder changes | local | Swift | |

### 1.2 Project files, search, Git

All go through `ProjectTools` (`project-tools.ts`). Root must be a known project or session cwd (`:43-49`). If a session's cwd
resolves to that root, the session route is used (`rust-runtime.ts:1139`); otherwise local Node code runs.
Proposed daemon change for this group: the same handlers under a workspace-scoped route. `D:project.rs` functions already take a root path.

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `listProjectFiles` | Directory listing (`project-tools.ts:51`) | GET `/v1/sessions/{id}/fs/list` or local | move into daemon | Hides `.git`; 2000 entries; directories first; symlinks not followed |
| `listProjectAllFiles` | `git ls-files`, else bounded walk (`project-tools.ts:56-101`) | local always, no route | move into daemon | 5000 results, depth 30, 20,000 visits, ignore set `:23` |
| `readProjectFile` | Text / image / binary preview (`project-tools.ts:102`) | GET `/v1/sessions/{id}/fs/read` or local | move into daemon | 1 MiB cap, NUL means binary, images as data URL, version = sha256 |
| `mutateProjectFile` | create-file, create-directory, rename, save, trash (`project-tools.ts:115-153`) | POST `/v1/sessions/{id}/fs/write`, `/fs/mkdir`, `/fs/rename`, or local | move into daemon | **Trash is always local** (`shell.trashItem`): keep in Swift with `FileManager.trashItem`; `/fs/remove` is a hard delete. Save needs matching version. Refuses symlinks. Serial per root |
| `searchProject` | Text search (`project-tools.ts:155`) | POST `/v1/sessions/{id}/search` or local | move into daemon | New search cancels the old; 12 s, 10,000 files, 500 matches; one match per line; 15 s client timeout |
| `cancelProjectSearch` | Aborts the running search | local | drop | Cancel the Swift task. Whether the daemon stops work on disconnect: unverified |
| `getProjectGitStatus` | Status (`project-tools.ts:225`) | GET `/v1/sessions/{id}/git/status` or local | move into daemon | Repo-root check always runs local git (`:218`) and rejects subfolders with the real root path |
| `getProjectDiff` | Unified diff of one file (`project-tools.ts:238`) | GET `/v1/sessions/{id}/git/diff` or local | move into daemon | Untracked files shown as all-added; renames pass the original path |
| `getProjectDiffContents` | Both full versions for side-by-side (`project-tools.ts:263`) | local always, no route | move into daemon | staged: HEAD vs index; unstaged: index (or HEAD) vs worktree |
| `getProjectGitHistory` | Last 30 commits (`project-tools.ts:229`) | GET `/v1/sessions/{id}/git/history` or local | move into daemon | Empty list before first commit |
| `mutateProjectGit` | stage, unstage, commit (`project-tools.ts:297`) | POST `/v1/sessions/{id}/git/stage`, `/git/commit` or local | move into daemon | 500 paths; paths must be in current status; unstage before first commit uses `rm --cached` |

### 1.3 Built-in browser (details in section 4)

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `browser.getState` | State snapshot (`browser-manager.ts:87`) | local | Swift | |
| `browser.setBounds` | Places the web view (`browser-manager.ts:473`) | local | Swift | `ownerId`: only the owning pane may hide it |
| `browser.newTab` | (`browser-manager.ts:510`) | local | Swift | 12 tabs; the oldest is closed silently |
| `browser.selectTab` | (`:515`) | local | Swift | |
| `browser.closeTab` | (`:554`) | local | Swift | |
| `browser.navigate` | (`:577`) | local | Swift | http(s) only; bare `localhost` becomes http, other bare hosts https (`browser-cdp.ts:53`) |
| `browser.back` | (`:582`) | local | Swift | |
| `browser.forward` | (`:592`) | local | Swift | |
| `browser.reload` | (`:602`) | local | Swift | |
| `browser.stop` | (`:610`) | local | Swift | |
| `browser.setDevMode` | Relaxes `eval` approval on loopback only (`browser-cdp.ts:113`) | local | Swift | In memory only |
| `browser.toggleDevTools` | Opens or closes DevTools (`browser-manager.ts:624`) | local | Swift | **Degraded**: only `isInspectable`, the user opens Web Inspector by hand |
| `browser.getConsole` | Last 200 entries | local | Swift | Workaround, incomplete |
| `browser.getNetwork` | Last 200 entries | local | Swift | **Degraded**: no public API for full network events |
| `browser.clearTelemetry` | (`:647`) | local | Swift | |
| `browser.resolveApproval` | allow_once / allow_host / deny (`:658`) | local | Swift | 60 s timeout means deny; `allow_host` never covers `eval` |
| `browser.resolveHumanTakeover` | Ends a handoff (`:676`) | local | Swift | 300 s timeout is an error |
| `browser.subscribeState` | State push, telemetry coalesced at 80 ms (`:123`) | local | Swift | |
| `browser.subscribeReveal` | Opens the pane when an agent acts; `urgent` for approval (`:131`) | local | Swift | |

### 1.4 Model sources, bots, swarm

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `modelSourceAction` | `index.ts:1625`, `rust-runtime.ts:1406` | POST `/v1/model-sources` | daemon as is | Needs capability `model.sources.v1`; 45 s; shares the serial account queue; returned accounts replace the list; invalid accounts filtered (`S:model-sources.ts:60`) |
| `subscribeModelSources` | Echo of this app's own changes | local | Swift | Shared store. Changes from other clients are not pushed today |
| `botWork` | Local job queue (`index.ts:1639`, 2.6) | uses `/v1/bots`, `/v1/agent-sessions*`, `/v1/sessions/{id}*` | move into daemon | Stops with the app; full rules in 2.6 |
| `onBotWorkChanged` | Queue change event | local | move into daemon | Needs an event scope |
| `botAction` | `index.ts:1649`, `rust-runtime.ts:1418` | POST `/v1/bots` | daemon as is | Capability `bots.v1`; 45 s; refresh except list, memory.*, feishu.test, feishu.access.update |
| `subscribeBots` | Echo of own changes | local | Swift | As model sources |
| `swarmAction` | `index.ts:1668`, `rust-runtime.ts:1455` | POST `/v1/swarms` | daemon as is | Capability `swarm.v1`; 180 s for create, add, model, kill, else 45 s |
| `onSwarmsChanged` | Echo of own mutations | local | Swift | |
| `readSwarmScreenshot` | Reads a local image (`index.ts:1729-1814`) | POST `/v1/swarms` (kind `get`) to authorize paths outside known roots | Swift | 15 MB, extension allow-list, realpath containment. A path outside is allowed only if that swarm lists it |

### 1.5 Shell, menus, clipboard

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `platform` | Constant | local | drop | |
| `listNetworkInterfaces` | Non-internal IPv4 (`index.ts:1298`) | local | Swift | `getifaddrs`. Only feeds the `daemonBind` setting, which appears unused by the Rust daemon (2.1) |
| `openWindowMenu` | Popup menu, returns null on macOS (`window-menu.ts:6`) | local | drop | Windows/Linux only |
| `setMenuLanguage` | Rebuilds the menu in zh or en (`index.ts:1002`) | local | Swift | Language is stored in localStorage, not `desktop.json` |
| `subscribeMenuAction` | Menu commands (`application-menu.ts:12-84`) | local | Swift | Full shortcut list in 2.10 |
| `openExternal` | `S:external-url.ts` then `shell.openExternal` | local | Swift | Blocks javascript:, data:, vbscript:, control characters, drive paths. Allows custom schemes |
| `readClipboard` | `index.ts:1175` | local | drop | No renderer caller |
| `saveTerminalClipboardImage` | Pasted image to file path (`index.ts:1176`) | local | Swift | A copied file wins over image data; PNG 20 MB; 0600; never cleaned up |
| `openTerminalContextMenu` | Copy / Paste menu (`index.ts:1195`) | local | Swift | |
| `openTerminalStream` | WS to MessagePort bridge for xterm (`index.ts:1202`, `terminal-stream-bridge.ts`) | GET `/v1/terminals/{id}/stream-capabilities`, WS `/v1/terminals/{id}/stream` | drop | Caller is `R:TerminalPane.tsx`. Replaced by the native stream |
| `writeClipboard` | Truncates at 4,000,000 characters (`index.ts:1292`) | local | Swift | |

### 1.6 Snapshot, daemon, projects, session flags

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `getSnapshot` | Merged state (`state-store.ts:464`) | many, see 2.2 | Swift | Becomes the Swift model |
| `subscribeSnapshot` | Diffed patches (`S:snapshot-patch.ts`) | GET `/v1/events/stream` and others | Swift | Drop the IPC diffing, keep the refresh rules in 2.2 |
| `startDaemon` | `index.ts:1070`, 2.3 | GET `/v1/health` | Swift | |
| `stopDaemon` | `rust-process.ts:348` | POST `/v1/shutdown` | Swift | 700 ms, then SIGTERM, then SIGKILL at 1.8 s |
| `restartDaemon` | `rust-runtime.ts:507` | POST `/v1/shutdown` or launchctl | Swift | An externally owned daemon is restarted via launchd |
| `chooseProject` | Folder panel, remember path (`index.ts:1073`) | local | Swift | |
| `forgetProject` | `state-store.ts:980` | local | Swift | A folder with daemon sessions comes back, since projects = local + `/v1/workspaces` (`:719`) |
| `renameProject` | Alias (`state-store.ts:996`) | local | Swift | Keys are lowercased paths |
| `setProjectPinned` | `state-store.ts:1007` | local | Swift | |
| `setWorkspaceTabs` | `index.ts:1115` | POST `/v1/workspaces/tabs` | daemon as is | 64 ids; then a tabs-only refresh. Shared with mobile |
| `setSessionPinned` | `state-store.ts:1034` | local | Swift | Pinning clears the archive mark and the reverse |
| `setSessionArchived` | `index.ts:1097`, `rust-runtime.ts:1970` | POST `/v1/sessions/{id}/archive`, `/resume` | daemon as is | Resume may carry `nativeId`; 180 s |
| `nativeConversationCandidates` | `index.ts:1104` | GET `/v1/sessions/{id}/native-candidates` | daemon as is | Query 300 characters; 30 s |
| `setSessionUnread` | `state-store.ts:1048` | local | Swift | Not shared with mobile |
| `forgetMissingSession` | Prunes local ids (`state-store.ts:1116`) | local | Swift | Triggered by a missing-session error |
| `renameSession` | `rust-runtime.ts:1105` | GET then PATCH `/v1/sessions/{id}` | daemon as is | Sends `revision`; conflict on concurrent edit |
| `revealPath` | Finder, known paths only (`index.ts:1311`) | local | Swift | |
| `openWindowsTerminal` | On macOS runs `/usr/bin/open -a Terminal` (`index.ts:1316`) | local | Swift | Windows name, but used on macOS (`R:App.tsx`, `R:workspace/SessionToolbar.tsx`) |

### 1.7 Sessions and chat

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `createSession` | Validate, then map (`index.ts:1395`, `rust-runtime.ts:1796-1860`) | POST `/v1/terminals` or `/v1/agent-sessions` | daemon as is | See 2.5: `native-*` account ids are omitted, yolo becomes autoApprove, custom command needs a confirm dialog, 180 s |
| `createCrossModelChild` | `rust-runtime.ts:1467` | POST `/v1/agent-sessions/{id}/cross-model-children` | daemon as is | Revision at least 1, task 65,536; 180 s |
| `listSessions` | `rust-runtime.ts:1076` | GET `/v1/sessions/sidebar`, `/v1/sessions/summary`; POST `/v1/sessions/sidebar/lookup` | daemon as is | Pinned ids are paged through a locally built cursor; Swift can page the id list itself |
| `cancelSessionPage` | Aborts by request id (`request-registry.ts`) | local | drop | Task cancellation. Registry allowed 32 at once, 8 s default |
| `readTimeline` | `index.ts:1369` | GET `/v1/sessions/{id}/timeline` | daemon as is | |
| `readTimelineChanges` | Long poll (`index.ts:1374`) | GET `/v1/events?scope=timeline:{id}&waitMs=15000` | daemon as is | Client timeout 25 s |
| `lookupTimeline` | `index.ts:1383` | POST `/v1/sessions/{id}/timeline/lookup` | daemon as is | 40 ids |
| `readTimelineText` | `index.ts:1390` | GET `/v1/sessions/{id}/timeline/{record}/body` | daemon as is | Long text is paged |
| `getSessionView` | Older terminal and chat polling (`index.ts:1440`, `rust-runtime.ts:361`) | GET `/v1/terminals/{id}/snapshot`, `/output` | drop | Live callers `R:TerminalPane.tsx`, `R:ChatPane.tsx:1482` (only when the timeline is not paged; Rust returns null for structured). Replaced by stream and timeline. This also drops support for terminals whose host lacks streaming: confirm none remain |
| `cancelSessionView` | Aborts the above | local | drop | Same |
| `interact` | Eight message types (`index.ts:1471`, 2.5) | POST `/v1/agent-sessions/{id}/send`, `/permission`, `/question`, `/approval-policy`, `/queue/{qid}/remove`, `/queue/{qid}/guide`; `/v1/terminals/{id}/input`, `/resize` | daemon as is | Input never retried; attachment limits; "always" approval is reduced to allow |
| `forkSession` | `index.ts:1477` | POST `/v1/agent-sessions/{id}/fork` | daemon as is | 180 s |
| `interruptSession` | `index.ts:1482` | POST `/v1/agent-sessions/{id}/interrupt` or `/v1/terminals/{id}/input` | daemon as is | A terminal session gets Ctrl-C |
| `killSession` | Confirm, then archive (`index.ts:1483`) | POST `/v1/sessions/{id}/archive` | drop | No renderer caller; `setSessionArchived` covers it |
| `getToolOutput` | `index.ts:1492` | GET `/v1/agent-sessions/{id}/tool-output` | daemon as is | |
| `getSubagentEvents` | `index.ts:1497` | GET `/v1/agent-sessions/{id}/subagents/{subagent}/events` | daemon as is | |
| `getUsage` | `index.ts:1507` | GET `/v1/usage` | daemon as is | 25 s; the UI caches the last result |
| `getSkillSuggestions` | `index.ts:1516` | GET `/v1/agent-sessions/{id}/suggestions?kind=skill` | daemon as is | |
| `listSkills` | `index.ts:1142` | GET `/v1/skills?cwd` | daemon as is | cwd must be a known project |
| `revealSkill` | Lists again, checks path, opens Finder (`index.ts:1149`) | GET `/v1/skills?cwd` | Swift | |
| `getAgentModes` | `index.ts:1522` | GET `/v1/agent-sessions/{id}/modes` | daemon as is | |
| `setAgentMode` | `index.ts:1526` | POST `/v1/agent-sessions/{id}/modes` | daemon as is | |
| `getLaunchModels` | `index.ts:1531` | GET `/v1/launch/models` | daemon as is | Falls back to the native account; 30 s |
| `getAgentModels` | `index.ts:1537` | GET `/v1/agent-sessions/{id}/models` | daemon as is | |
| `setAgentModel` | `index.ts:1541` | POST `/v1/agent-sessions/{id}/models` | daemon as is | |
| `switchAgentModelSource` | `index.ts:1550` | POST `/v1/agent-sessions/{id}/model-source` | daemon as is | Then list accounts again and refresh |

### 1.8 Orchestration and templates

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `orchestrationAction` | 23 allowed methods (`index.ts:52-61`, `:1558`, `rust-orchestration.ts:257`) | `/v1/runs*`, `/v1/tasks*`, `/v1/workers/start`, `/v1/workers/stop`, `/v1/worktrees/{id}/inspect`, `/cleanup`, `/v1/schedules*` | daemon as is | Mapping and rules in 2.7 |
| `getOrchestrationTask` | Full task text (`index.ts:1586`) | GET `/v1/tasks/{id}` | daemon as is | |
| `getOrchestrationRunTasks` | `index.ts:1593` | GET `/v1/tasks?runId` | daemon as is | |
| `saveWorkflowTemplate` | `state-store.ts:1061` | local | Swift | 200 nodes, name 120, description 500, title 2000, spec 20,000, 5 skills. Moving it into the daemon would share templates with mobile |
| `deleteWorkflowTemplate` | `state-store.ts:1084` | local | Swift | |
| `resolveGate` | `index.ts:1600` | POST `/v1/gates/{id}/resolve` | daemon as is | |
| `settleOrchestrationDispatch` | `index.ts:1606` | POST `/v1/dispatches/{id}/settle` | daemon as is | Outcome required, 20,000 characters |

### 1.9 Accounts, devices, relay, settings

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `accountAction` | Allowed types, serial queue (`index.ts:1828`, `rust-runtime.ts:1226`) | POST `/v1/accounts` | daemon as is | Delete confirm, managed accounts only; blank API key keeps the old one; `api.test` 45 s, or 90 s for the engine test |
| `getAccountModels` | `index.ts:1614` | POST `/v1/accounts` | daemon as is | Capability `agent.account.api.models`; 35 s; saved account or complete draft, never mixed |
| `getAccountConfig` | `index.ts:1826` | POST `/v1/accounts` | daemon as is | Capability `agent.account.config` |
| `setAccountConfig` | `index.ts:1827` | POST `/v1/accounts` | daemon as is | Optimistic revision (sha256); content 16,384 |
| `pairDevice` | `index.ts:1845`, `rust-runtime.ts:1980` | POST `/v1/pairings` | daemon as is | Default name is the text "Windows device" |
| `revokeDevice` | Confirm (`index.ts:1858`) | DELETE `/v1/devices/{id}` | daemon as is | |
| `relayAction` | Runs `prosperod-rs relay ...` (`index.ts:1869`, `rust-runtime.ts:2000`) | today local CLI; use GET and PATCH `/v1/relay` | daemon as is | PATCH takes `enabled`, `url`, `rotateKey` (`crates/prospero-protocol/src/management.rs:581`). Confirm before rotating. Status JSON shape versus `RelayView`: compare first |
| `updateSettings` | `index.ts:1888`, `S:desktop-settings.ts` | local | Swift | Theme, login item, unknown keys rejected; `daemonBackend` and `fullAccessPermission` go away |
| `clearLogs` | Confirm (`index.ts:1912`) | local | Swift | |

### 1.10 Remote hosts and shells

These talk to other computers' daemons (WS `/ws`, or a relay), never to the local one. See 2.8.

| Method | Main process | Endpoint | Home | Easy to lose |
|---|---|---|---|---|
| `listRemoteHosts` | `remote-host-store.ts:19` | local | Swift | Secrets never leave the store |
| `importRemoteHost` | Pairing text (`index.ts:1008`) | local | Swift | 65,536 characters; keeps the client keys when re-pairing the same host; disconnects first |
| `removeRemoteHost` | `index.ts:1014` | local | Swift | Also removes that host's workspaces |
| `connectRemoteHost` | `remote-shell-manager.ts:57` | remote `/ws` | Swift | |
| `listRemoteWorkspaces` | `remote-workspaces.ts:131` | local | Swift | |
| `listRemoteDirectories` | `remote-workspaces.ts:133` | remote `workspace.list` | Swift | 10 s; roots other than home need a capability |
| `addRemoteWorkspace` | `remote-workspaces.ts:139` | remote `workspace.list` | Swift | 200 records; id is a hash of host and path |
| `forgetRemoteWorkspace` | `index.ts:1031` | local | Swift | |
| `renameRemoteWorkspace` | `index.ts:1036` | local | Swift | 80 characters |
| `listRemoteWorkspaceShells` | `remote-workspaces.ts:148` | remote session catalog | Swift | |
| `openRemoteWorkspace` | Reuse or create a shell (`remote-workspaces.ts:162`) | remote `workspace.list`, `session.create` | Swift | Checks the folder is unchanged; one open at a time per workspace |
| `subscribeRemoteWorkspaces` | List changes | local | Swift | |
| `createRemoteShell` | `remote-shell-manager.ts:88` | remote `session.create` | Swift | 15 s; an unconfirmed create blocks a second one |
| `listRemoteShells` | `remote-shell-manager.ts:112` | remote session catalog | Swift | 128 |
| `attachRemoteShell` | `remote-shell-manager.ts:145` | remote `session.attach` | Swift | The newest owner controls |
| `detachRemoteShell` | `remote-shell-manager.ts:159` | local | Swift | |
| `sendRemoteShellInput` | `index.ts:1057` | remote `term.input` | Swift | 350,000 base64 characters |
| `resizeRemoteShell` | `index.ts:1061` | remote `term.resize` | Swift | 2-500 by 2-300; ignored unless owner |
| `killRemoteShell` | `index.ts:1065` | remote `session.kill` | Swift | |
| `disconnectRemoteHost` | `remote-shell-manager.ts:182` | local | Swift | |
| `subscribeRemoteShell` | Output and connection events | remote `term.*` | Swift | |

The preload also sets window appearance attributes (`P:7-19`; `S:window-appearance.ts`): no glass when Reduce Transparency or
Increase Contrast is on. Swift: use the system accessibility settings.

## 2. Subsystems with real logic

### 2.1 State store (`state-store.ts`)

- Merges local preferences with daemon data into one snapshot, writes logs, and gates which paths may be opened.
- Persists `<rustHome>/desktop/desktop.json`, 0600, **not atomic** (`:1399-1402`). Keys: `projects`, `settings`, `sessionTitles`,
  `projectAliases`, `pinnedProjectPaths`, `pinnedSessionIds`, `archivedSessionIds`, `unreadSessionIds`, `workflowTemplates`.
- `settings` keys: `startDaemonOnLaunch`, `daemonBackend`, `fullAccessPermission`, `minimizeToTray`, `launchAtLogin`, `theme`,
  `workspaceSort`, `terminalFontFamily`, `terminalFontSize` (8-48), `uiFontFamily`, `daemonBind` (`:243-254`, `:1170-1193`).
- Persists `<rustHome>/desktop/desktop.log`: last 500 lines, 500k characters, 120 ms flush, secrets redacted (`:1203-1221`).
- Swift must replicate:
  - Projects = local list plus daemon workspaces (`:719-721`). Managed bot workspaces are hidden (`S:bots.ts:140`).
  - Archive state comes from the daemon when it has `session.lifecycle.v1`; local marks only matter otherwise.
  - Pin and archive exclude each other. Path comparison is case-insensitive.
  - Path gate for Finder, Terminal, skills and file tools (`:1245`).
  - API keys, credentials and tokens stripped from accounts before the UI sees them (`:1195`).
- Not needed: structural sharing, the 12/16 MB compaction (`:38-200`) and patch diffing. They exist for IPC.
- `daemonBind`: `RustProcess` passes only `serve --data-dir --remote-ws`. The setting appears to affect only the old Node daemon. Remove it or wire it up.

### 2.2 Rust runtime: projections and event streams (`rust-runtime.ts`)

- Full read (`:592-715`), in parallel: GET `/v1/sessions/summary`, `/v1/sessions/sidebar` (active and archived), `/v1/workspaces`,
  `/v1/workspaces/tabs`, `/v1/health`, `/v1/devices`, `/v1/schedules`, `/v1/agent-sessions/queues`, `/v1/agent-sessions/controls`, plus orchestration.
- Window: up to 500 active sessions in pages of 100, plus 100 archived (`:21-22`, `:27-74`). Older ones come from `listSessions`.
- Streams: SSE GET `/v1/events/stream`, one for `sessions` and one for `orchestration` (`:765-817`). Backoff 250 to 2000 ms.
  `resync` forces a full read. Events are coalesced for 16 ms (`:23`).
- Targeted patch (`:927-1002`): allowed only if sequence numbers are contiguous, all ids are known, and no archive, attention or
  workspace change happened. Otherwise a full read.
- Timers (`:1004-1074`): 2 s maintenance with SSE, 500 ms polling without it, 2 s after an error with re-attach, devices every 15 s,
  health/devices/schedules cached 15 s, orchestration reused for at most 2 s, active runs read again every 4 s.
- Swift must replicate:
  - The stored cursor is the minimum of the parallel reads' `latestSeq`, so no event is skipped.
  - A failed secondary read keeps old data instead of blanking the UI.
  - A changed pid or base URL resets cursors and caches (`:594-606`).
  - `waiting_permission` maps to `waiting_approval`; pending counts are 0 or 1; queue 50 (`:346-357`, `:280`).
- Terminal recovery cache (`terminal-recovery.ts`): `<daemonDir>/desktop-recovery/<id>.json`, 8 entries, 2 MiB. Used only by `getSessionView`. Drop with it.

### 2.3 Daemon lifecycle (`rust-process.ts`, `host-environment.ts`, `rust-client.ts`)

- **Attach** (`:130-157`): read `<daemonDir>/connection.json` (`apiVersion`, `pid`, `baseUrl`, `token`). Refuse it unless it is a regular file,
  not a symlink, one link, at most 4096 bytes, owner-only, owned by this user, and the pid is alive (`:234-249`). Then GET `/v1/health`, 2.5 s.
- **Version check**: sha256 of the bundled binary versus `health.buildId`; `lsof` finds a daemon still running from a replaced or moved bundle (`:107-125`).
- **Upgrade**: if no runtime session is active, POST `/v1/shutdown?expectedBuildId=` and wait up to 20 s. Otherwise postpone and retry on every poll
  (`:326`, `rust-runtime.ts:1017`). **Losing this either kills running sessions or never upgrades.**
- **Launch** (`:175-232`): `prosperod-rs serve --data-dir <daemonDir> --remote-ws`; wait up to 120 s for one JSON `ready` line on stdout (16 KiB).
  If launch fails, wait 10 s in case another process won the race.
- **launchd**: label `ai.prospero.daemon.rust`; used only if the plist mentions this data folder; `launchctl kickstart -k` (`:263-324`).
- **Quit**: stops the daemon only if this app started it (`index.ts:2020-2030`).
- **Environment**: `PATH`, `PROSPERO_NODE`, `PROSPERO_LEGACY_HOME` (`index.ts:147-155`). GUI apps get a minimal PATH, so a login shell is asked for PATH and
  node with marker lines, 5 s timeout, 60 s cache, then common install paths (`host-environment.ts:44-116`).
  Still required: the daemon uses `PROSPERO_NODE` (`D:plugins.rs:2272`, `D:agent/claude.rs:1045`) and must find the agent CLIs.
- **Client rules** (`rust-client.ts`): loopback only, 64-hex token, 7 s default timeout, 2 MiB response cap, no redirects; `busy` carries a retry delay of 100-5000 ms.
- **Packaging trap**: the LaunchAgent installer writes the binary path next to the script, that is inside the app bundle, plus
  `AssociatedBundleIdentifiers` `ai.prospero.desktop`, `KeepAlive`, `ThrottleInterval` 10, port 7424, bind 0.0.0.0
  (`apps/desktop/scripts/install-rust-daemon-launchagent.sh:23,29-30,66-110`). The native bundle must keep the path and id, or reinstall the agent.
- `daemon-runtime.ts`, `runtime-switch.ts`, `legacy-orchestration-projection.ts`, `orchestration-projection-worker.ts` serve the old Node daemon. Drop them if
  the native app is Rust-only. A stored `backend: "legacy"` preference should then be ignored.

### 2.4 Terminal transport (`native-ghostty.ts`, `threaded-ghostty.ts`, `R:terminal-stream-controller.ts`)

The main process imports its stream controller from the renderer folder, so deleting the renderer deletes this too.
The relay process, socket, worker thread and temporary config folder all go away. `apps/mac` already has a stream, frame codec and query filter; its coverage of the list below was not checked.

- Wire format: 16-byte header, version 1, payload 1 MiB, input frame 8192 bytes (`S:terminal-stream.ts`).
- Input lease with acquire, takeover, release. Read-only while syncing, observing or exited.
- Acknowledge a frame only after it is rendered. Resume with cursor and epoch. On a history gap, reset the screen and attach again on the same view (`native-ghostty.ts:491-513`).
- On a resize frame, read the snapshot, set the grid first, reset, then paint; skip frames the snapshot already covers (`:409-436`).
- The daemon answers terminal queries. Queries must be hidden from Ghostty and its automatic replies stripped, also when split across frames (`native-terminal-wire.ts:25-85`).
- Hidden for 30 s: suspend the stream, but only if a snapshot can be read and nothing is unacknowledged (`:591-652`).
- Switching: old surface stays 34 ms after the new one shows, but loses keyboard focus at once (`threaded-ghostty.ts:12,111-133`).
- Resize: one request at a time, only the latest kept, retry in 150 ms when busy (`:1054-1076`). Input queue 256 KiB, 128 operations, small writes merged, never replayed (`native-terminal-operation-queue.ts`).
- Paste: Finder files become shell-escaped paths; an image without a file becomes a saved PNG path (`index.ts:174-220`).

### 2.5 Session creation and interaction (`index.ts:1395-1475`, `rust-runtime.ts:1796-1960`)

- cwd must be a known project, a live worktree, or a session's cwd (`S:session-launch-options.ts:83`), and must exist.
- Terminal: columns 20-500 (120), rows 5-300 (40); model and effort only for claude, codex, pi, agy.
- Structured: `native-claude`, `native-codex`, `native-pi`, `native-agy` are sent as no account; opencode needs an account; mode is not sent for deepseek or pi; preset only for deepseek; resume with fork is refused.
- Terminal input over HTTP: 8 KiB pieces, order kept per session, 32 writes or 1 MiB queued, never retried (`rust-runtime.ts:1204`).
- Attachments: main accepts 6 images, 8 MiB base64 each, 15 MiB in total; the UI limit is stricter: 5 MiB each, 10 MiB in total (`R:chat-events.ts:40-42`).
- Two gaps to fix rather than copy: "always allow" is sent as a plain allow; `agent.compact` is implemented (`rust-runtime.ts:1935`, POST `/v1/agent-sessions/{id}/compact`) but blocked by the allow-list (`index.ts:62`).

### 2.6 Bot work queue (`bot-work.ts`, `reminder-dispatch.ts`, `S:bot-work.ts`)

- Runs delegated jobs in child sessions. Persists `<rustHome>/desktop/bot-work-v1.json` (atomic, 0600): `jobs[]`, `limit`. Jobs hold `id`, `number`, `parent`, `anchor`,
  `prompt`, `dispatch`, `createdAt`, `updatedAt`, `state`, `attempt`, `agent`, `accountId`, `model`, `effort`, `attachments` (base64), `after`, `worker`, `result`.
- Reads `<rustHome>/desktop/reminder-projects.json` (array of `project`, `workspace`, `hints`); this app only reads it (`reminder-dispatch.ts:8-41`).
- Rules: tick 1.4 s; 5 parallel (1-8); 100 queued; a code job never shares a workspace with another job (`:267-301`); a job can wait for another (`after`).
- The worker id is saved **before** sending; an uncertain send is never repeated. Eight missing checks fail the job. Archive retries at 0, 350, 1200 ms. Result 128k.
- Job folders: `<rustHome>/desktop/bots/master/workspace/<job>/<attempt>` (`:325`).
- The safety text in `workerBrief` (`reminder-dispatch.ts:66`) and dispatch validation are part of the behaviour.
- `routeWork` (`S:bot-work.ts:49-114`) is Chinese text parsing in the UI layer: port it with the UI.
- Migration: running jobs must be adopted by worker id, not restarted. The daemon and an old Electron app must never both run the queue.

### 2.7 Orchestration (`rust-orchestration.ts`, `orchestration-projection.ts`, `index.ts:1558-1612`)

- Window: 100 runs (active first), 2000 tasks, 2000 dispatches, 1000 gates, 1000 worktrees; 6 parallel reads; cached per run by status, `updatedAt` and `graphRevision`; active runs expire after 5 s (`:9-78`).
  Partial failures are shown but never cached. Task activity comes in pages of 200 from `/v1/runs/{id}/task-activities`.
- Projection cuts spec to 320 and result to 400 characters with truncation flags; full text via `getOrchestrationTask`.
- **`run.automation` stays in the projection** (`orchestration-projection.ts:56`): running versus paused is read from it.
- `worker.start` sends `Prefer: respond-async` and polls `/v1/workers/start-operations/{id}` every 250 ms (`rust-client.ts:556-575`).
- Checks before sending: run, task and worktree exist; start only from a known project; `run.delete` and `worktree.cleanup` need confirmation. 180 s for start, inspect, cleanup; 60 s otherwise.
- Persists nothing locally (Rust backend).

### 2.8 Remote hosts, shells, workspaces

- `remote-host-store.ts`: `<userData>/remote-hosts.json`, `{v: 1, data: <base64 safeStorage>}`. Decrypted records: `id`, `name`, `addrs`, `port`, `token`, `daemonPubKey`, `relay`, `clientKeys`, `lastConnectedAt`. A damaged file is kept, never overwritten.
- `remote-workspaces.ts`: `<userData>/remote-workspaces.json`, plain JSON `{version: 1, workspaces[]}`: `id`, `hostId`, `hostName`, `cwd`, `name`, `root`, `path`, `createdAt`, `lastOpenedAt`. Atomic with fsync, 1 MiB, 200 records.
  `id` = `remote-` + first 40 hex of sha256(hostId, NUL, normalized cwd) (`:16-19`); a mismatch rejects the whole file.
- `remote-shell-client.ts`:
  - All LAN addresses race; the relay joins after 750 ms; 6 s per attempt.
  - Handshake with ephemeral keys and a proof against the paired daemon key (`packages/protocol/src/crypto.ts`), NaCl box, JSON messages.
  - Ping after 10 s of silence, drop after 15 s without pong. Terminal output is acknowledged with `term.ack`.
  - Auth failed, revoked, untrusted and version errors are final: no reconnect.
- `remote-shell-manager.ts`: reconnect after 250, 500, 1000, 2000, 5000 ms and attach again from the last sequence. An unconfirmed create blocks another create for that folder until checked.
- Swift needs a NaCl box implementation (vendored) and Keychain storage. Alternative: put the client in the daemon. `D:remote_crypto.rs` has only `server_handshake_*`, so that also means new code.

### 2.9 Files and Git (`fs-ops.ts`, `git-ops.ts`)

- Every path is resolved with realpath and must stay inside the root; new files are checked through their parent (`fs-ops.ts:51-83`). `.git` is always refused.
- Git runs without the user's `GIT_*` variables and with `LC_ALL=C`, `GIT_OPTIONAL_LOCKS=0`, `GIT_LITERAL_PATHSPECS=1`, `GIT_TERMINAL_PROMPT=0`; 30 s, 2 MiB (`git-ops.ts:59-92`).
- Status uses `--porcelain=v1 -z`; renames consume an extra field (`:139-158`). No state persisted.
- `/v1/sessions/{id}/git/discard` and `/fs/remove` exist but the desktop does not use them.

### 2.10 Window, menu bar item, dock, notifications

- **Window state**: `<userData>/window-state.json`, `x`, `y`, `width`, `height`, `maximized` (`index.ts:261-312`). Default 1480x920, minimum 760x560, saved 250 ms after a change, clamped to a visible display, not saved in full screen.
- **Close**: hides if `minimizeToTray`, otherwise quits (`:527-543`). Unsaved editor changes ask before closing (`:498`).
- **Menu bar item**: open, start daemon, restart daemon, quit; template icon (`:579-612`).
- **Dock**: progress bar while running or waiting (`:434-442`). No badge is used.
- **Notification**: when the total of pending approvals and questions rises, one notification with only the count, plus a dock bounce (`:443-446`). Clicking it does nothing special. Improve: name the session and open it.
- **Login item**: `launchAtLogin` starts with `--background` (hidden). Swift: `SMAppService`; it passes no arguments, so the hidden start needs another signal. The old login item must be removed.
- **Single instance**; flags `--self-check`, `--smoke-test`, `--screenshot`, `--background`. CI uses the smoke test.
- **Menu shortcuts** (`application-menu.ts`): Cmd-, settings; Cmd-N new; Cmd-P quick open; Cmd-W close tab; Shift-Cmd-W close window; Shift-Cmd-F search; Cmd-K palette; Cmd-B sidebar; Opt-Cmd-F focus; Shift-Cmd-B browser; Cmd-[ and ] back and forward; Shift-Cmd-[ and ], Ctrl-Tab, Ctrl-Shift-Tab tabs; Cmd-1 to 8, Cmd-9 last tab; zoom.
- At launch: menu, browser bridge, window, daemon, account list, bot queue, in that order (`:1965-2005`).
- `renderer-recovery.ts` (reload after a crash) is not needed.
- **Updater**: none found.

### 2.11 Browser

`browser-manager.ts`, `browser-cdp.ts`, `browser-bridge.ts`: section 4.

## 3. Data migration

| Store | Format | Swift can read it | Action |
|---|---|---|---|
| `<rustHome>/desktop/desktop.json` | JSON | yes | Read as is, write atomically, keep unknown keys while both apps exist |
| `~/.prospero/desktop.json` | JSON | yes | First run only, if the file above is missing (`index.ts:93-104`) |
| `windows-desktop.json`, `windows-desktop.log` | fallback names (`state-store.ts:444-448`, `1344-1349`) | yes | Ignore, unless `desktop.json` is missing |
| `<rustHome>/desktop/desktop.log` | text | yes | Start fresh |
| `<rustHome>/desktop/bot-work-v1.json` | JSON | yes | Import into the daemon once |
| `<rustHome>/desktop/reminder-projects.json` | JSON, read only | yes | Keep the path |
| `<rustHome>/desktop/bots/master/workspace/...` | folders | yes | Keep; session cwds point there |
| `<userData>/window-state.json` | JSON | yes | Read once; Electron's y axis runs down from the top |
| `<userData>/remote-workspaces.json` | JSON | yes | Read as is; useless without the host pairings |
| `<userData>/remote-hosts.json` | **safeStorage** | **no** | See below |
| Chromium localStorage in `<userData>` | LevelDB | **no** | See below |
| Browser profile, partition `persist:prospero-browser` | Chromium | no | Users sign in again |
| `<userData>/terminal-attachments/<session>/*.png` | PNG | yes | Leave in place: old conversations may reference the paths |
| `~/Library/Application Support/Prospero/runtime-switch.json` | JSON: `backend`, `previousBackend`, `lastRollbackAt`, `lastRollbackReason` | yes | Ignore |
| `<daemonDir>/desktop-recovery/*.json` | JSON cache | yes | Delete |
| `<daemonDir>/browser-bridge.json` | JSON, one per run | n/a | Swift writes the same file |
| `<daemonDir>/connection.json` and the rest of `<daemonDir>` | owned by the daemon | yes | No change |

### Electron safeStorage

Used in one place: `remote-host-store.ts:4,79-107`. A search for other encryption or keychain use in `apps/desktop/src` found nothing else.
The file holds host tokens and `clientKeys`, the identity this Mac paired with. Losing it means pairing every remote host again; old device entries stay on those hosts until revoked.
The Keychain item name, key derivation, cipher and access list were **not verified**. Reading it from Swift would rely on Electron internals and may prompt the user.
Safer: a last Electron release writes the records into a Keychain item the new app can read, then the native app takes over.

### Renderer localStorage keys

- **User content:** `prospero.chatDrafts` (up to 40 unsent drafts, 7 days).
- **Workspace:** `prospero.openSessions`, `prospero.activeSession`, `prospero.activeView`, `prospero.activeRemoteWorkspace`, `prospero.remoteWorkspaceSelection.v1`, `prospero.dockShells.v1`, `prospero.contextDock.v1`, `prospero.workspace.expandedProjects`, `prospero.workspaceFocus`, `prospero.shellMode`, `prospero.sidebarOpen`, `prospero.sidebarWidth`.
- **Preferences:** `prospero.language`, `prospero.appearance.tint`, `prospero.appearance.material`, `prospero.conversationFontSize`, `prospero.terminal.mouse-mode` (also `prospero.terminal.mouse-mode:<id>`), `prospero.session.launch-preferences`, `prospero.newSession.modelSource`, `prospero.run-task-view`, `prospero.botChatViewMode.v2`.
- **Bots:** `prospero.botSessionId` (**which session is the Bot**), `prospero.reminders.done.v1`, `prospero.reminders.claimed.v1`.
- **Cache:** `prospero.accountUsage.v1`.

The same last Electron release can export these to a JSON file.

### Bundle and permissions

- `package.json` uses `assets/entitlements.mac.plist`: allow-jit, disable-library-validation, automation.apple-events. `build/entitlements.mac.plist` is a different file and is not the one referenced.
- Keep the Info.plist entries: local network, Apple Events, Downloads, Desktop and Documents usage texts, `NSBonjourServices` `_prospero._tcp`, category. Minimum system 14.0.
- Keep bundle id `ai.prospero.desktop` and the signing identity, so macOS privacy grants have the best chance to carry over (unverified).
- Bundled runtime folder: `prosperod-rs`, `prospero`, `prospero-execution-host`, `prospero-budget-host`, LaunchAgent scripts, manifest. The `prospero` CLI must sit next to the daemon: browser MCP setup finds it there (`D:browser_bridge.rs:166-177`).

## 4. Built-in browser automation

### 4.1 Contract the native app must host

- HTTP server on 127.0.0.1, random port, random 32-byte bearer token, constant-time check (`browser-bridge.ts:49-115`).
- File `<daemonDir>/browser-bridge.json`: `version` 1, `baseUrl`, `token`, `pid`; atomic, 0600; removed on stop.
- These are bridge routes, not daemon routes: `GET /v1/health`, `GET /v1/state`, `POST /v1/action` with `{action, params, sessionId}`; 256 KiB. If the client disconnects, the action is cancelled.
- The Rust client accepts only `http://127.0.0.1:<port>` with a live pid; timeout 75 s, or 330 s for `handoff` (`D:browser_bridge.rs:31-39,106-137`). If Swift keeps this contract, no daemon change is needed.

### 4.2 Callers

| Caller | How | Actions |
|---|---|---|
| MCP | `prospero mcp browser`, server `prospero_browser` (`D:browser_bridge.rs:449-470`) | 17: tabs, open, snapshot, click, type, press, scroll, select, wait, screenshot, console, network, eval, back, reload, close_tab, handoff |
| CLI | `prospero browser ...` (`D:bin/prospero.rs:1181`) | the same 17 |
| Bridge only | accepted, but neither exposes them | navigate, new_tab, select_tab, forward, stop |
| UI | `browser.*` in 1.3 | tabs, navigation, DevTools, console, network, approvals |

MCP is added automatically only for Codex (`D:agent/codex.rs:1892`) and Claude (`D:agent/claude.rs:1115`), and only if the bridge file is valid when the agent starts.
**So the bridge must be up before the daemon starts sessions**, as it is today.

Safety rules to keep (`browser-cdp.ts:113`, `browser-manager.ts:687`): open, navigate, new_tab, click, type, press, select and eval can need approval. Loopback is exempt except for eval. Eval is exempt only in dev mode on loopback.
One approval at a time, 60 s, then deny. Trusted hosts are kept in memory only. Snapshot, screenshot, scroll, wait, console and network never ask. Actions run one at a time, except tabs, console and network.

### 4.3 CDP methods

API names were checked in the WebKit headers of the installed SDKs. No WKWebView behaviour was tested. CDP is attached with version 1.3 through `webContents.debugger`.

| CDP | Used for (`browser-cdp.ts`) | WKWebView | Notes |
|---|---|---|---|
| `Runtime.enable` (236) | setup | equivalent | Not needed |
| `Runtime.evaluate` (544, 551, 574) | eval, wait | equivalent | `evaluateJavaScript`, `callAsyncJavaScript` in `WKContentWorld.page`. Result types differ; `callAsyncJavaScript` needs a function body, not an expression |
| `Runtime.callFunctionOn` (324, 447, 503) | element rect, clear, select | equivalent | Same API, element found by script |
| `Runtime.consoleAPICalled` event | console | workaround | `WKUserScript` at document start wraps `console`. Misses workers and messages from the browser itself |
| `Runtime.exceptionThrown` event | console errors | workaround | `error` and `unhandledrejection` listeners. Cross-origin script errors lose detail |
| `DOM.enable` (239) | setup | equivalent | Not needed |
| `DOM.getDocument`, `DOM.querySelector` (270, 275) | CSS selector | workaround | `document.querySelector` |
| `DOM.resolveNode` (318, 443, 497) | ref to element | workaround | Keep a ref map in an isolated content world; drop it on navigation |
| `DOM.scrollIntoViewIfNeeded` (298) | before click | workaround | `scrollIntoView` |
| `DOM.getBoxModel` (301) | click point | workaround | `getBoundingClientRect`; frame offsets and zoom handled by hand |
| `DOM.focus` (438) | typing | workaround | `element.focus()` |
| `Accessibility.enable` (240) | setup | workaround | Part of the next row |
| `Accessibility.getFullAXTree` (249) | snapshot with refs | workaround | No public access to the page's real tree. Compute role and name in script; results will differ. Closed shadow roots need `WKContentWorldConfiguration`, macOS 27 only. Cross-origin frames need a script per `WKFrameInfo` |
| `Input.dispatchMouseEvent` (349-362, 479) | click, wheel | workaround | Script events are untrusted (`isTrusted` false), so popups, file pickers and some sites fail. Sending `NSEvent`s to the web view may give trusted events: **unverified**, likely needs a visible window |
| `Input.dispatchKeyEvent` (412-428) | press | workaround | Same. Script key events do not perform default actions such as Tab or submit |
| `Input.insertText` (463) | type | workaround | `execCommand("insertText")` or native setter plus `input` event |
| `Page.enable` (238) | setup | equivalent | Not needed |
| `Page.captureScreenshot` (566) | screenshot | equivalent | `takeSnapshot`. Pixel size may differ on Retina. Hidden or zero-size view: unverified |
| `Network.enable` (237) | setup | no public equivalent | |
| `Network.requestWillBeSent` event | network list | no public equivalent | Partial: wrap `fetch` and XHR, `PerformanceResourceTiming`, `WKNavigationDelegate` for page loads |
| `Network.responseReceived` event | status codes | no public equivalent | Partial: wrapped `fetch` and XHR, plus page and frame navigations. Statuses of scripts, images and styles mostly missing |
| `Network.loadingFailed` event | failed requests | no public equivalent | Partial: element `error` events, no reason text |
| `Network.loadingFinished` event | bookkeeping | no public equivalent | Not needed on its own |

### 4.4 Electron APIs (`browser-manager.ts`)

| API | WKWebView | Notes |
|---|---|---|
| `WebContentsView`, `setBounds`, `setVisible` | equivalent | An `NSView`; the zoom arithmetic goes away |
| `loadURL`, `reload`, `stop` | equivalent | |
| `navigationHistory` | equivalent | `canGoBack`, `goBack`, ... |
| `did-start-loading`, `did-stop-loading`, `did-navigate`, `page-title-updated` | equivalent | Key-value observing and `WKNavigationDelegate` |
| `did-navigate-in-page` | equivalent | Observe `url`; refs must be cleared here too |
| `did-fail-load` | equivalent | Ignore cancelled loads; error texts differ and are returned to agents |
| `will-navigate` | equivalent | `decidePolicyFor`; http(s) and `about:blank` only |
| `setWindowOpenHandler` | equivalent | `createWebViewWith`; opens a new tab. `window.opener` is lost, as today |
| `session.fromPartition("persist:...")` | equivalent | `WKWebsiteDataStore(forIdentifier:)`, macOS 14 |
| `setPermissionRequestHandler` (allows only clipboard write and fullscreen) | workaround | Media capture has a delegate; geolocation's appears only in the macOS 27 SDK |
| `openDevTools`, `closeDevTools`, `isDevToolsOpened`, `devtools-opened/closed` | no public equivalent | `isInspectable` (macOS 13.3) only lets the user open Web Inspector |
| `debugger.attach` / `sendCommand` | no public equivalent | See 4.3 |

WebKit is not Chromium, so pages can also render and behave differently.

### 4.5 Result per action

| Action | Result with public API |
|---|---|
| tabs, open, navigate, new_tab, select_tab, close_tab, back, forward, reload, stop, handoff | full |
| eval, wait | full, minor differences |
| screenshot | full when visible; hidden unverified |
| scroll | script scrolling; no real wheel events |
| select, type | workaround, good for normal forms |
| snapshot | workaround, tree differs |
| click, press | workaround; fails where trusted events are required, unless `NSEvent` works |
| console | mostly |
| network | partial only |

Do a spike first: `NSEvent` click and key in a visible and in a hidden pane, snapshot in a hidden pane, role and name quality on three real sites.
If trusted input or network logs are required, the choices are private WebKit API, an external Chrome over CDP, or reduced features.

## 5. Windows-only code (delete later)

Keep: Windows support in the daemon, and Windows paths of **remote** hosts (`S:remote-workspaces.ts:53-62`).

- `daemon-runtime.ts:22-43,84-113,307-347`: quoting, administrator launch. The whole file is for the old daemon.
- `rust-process.ts:185,235,239`; `native-ghostty.ts:668-681` (named pipe); `host-environment.ts:49,75-80,110`; `git-ops.ts:85,101`.
- `state-store.ts:211,444-448,1405`; `project-tools.ts:33,36,110`; `remote-workspaces.ts:115`; `rust-runtime.ts:1144-1147,2004`.
- `window-menu.ts` and `S:window-menu.ts` (`WindowMenuRequest` part; `AppMenuAction` is used on macOS); `R:app-shell/WindowsTitlebar.tsx`.
- `index.ts`: title bar overlay 411-417 and 483, `wt.exe` 1327-1342, "Windows device" 1847, `setAppUserModelId` 1976.
- `fullAccessPermission` in `S:desktop-settings.ts:34-38` and `index.ts:1888-1911`.
- `package.json`: `win`, `nsis`, `optionalDependencies`, `prepare:runtime`, `dist`; `scripts/package.ps1`, `scripts/prepare-runtime.ps1`; job `windows-desktop` in `.github/workflows/ci.yml:111`. The job `macos-desktop` (`:89`) needs a native replacement.

## 6. Not checked

- Runtime behaviour of anything, including WKWebView.
- Whether session-scoped daemon results match the local Node results exactly (sort order, limits, diff text).
- Coverage of 2.4 by the current `apps/mac` code.
- Renderer-only logic. That belongs in `native-mac-parity-ui.md`.
