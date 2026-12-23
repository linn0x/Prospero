# Prospero for macOS

The native Mac app; it replaced the Electron one (last in `26512c96`). AppKit and SwiftUI on top of the
Rust daemon; no Electron or Node. Only the built-in browser may use WebKit. Until the parity lists are done,
the Electron app remains the one people use.

The window has one frame: the sidebar floats as glass, everything else lies on the window itself. One tab is
only a title; more become tabs. A Bot or swarm puts its own sections in that row. Surfaces are Liquid Glass on
macOS 26 and later, blurred before that, and solid when Settings or the system's accessibility options ask for it
(`Theme.swift`, `Glass`). The linked SDK decides whether macOS draws the real thing, so both build scripts mark it.

- Plan and acceptance: `docs/native-mac-plan.md`
- Parity lists: `docs/native-mac-parity-main.md`, `docs/native-mac-parity-ui.md`

## Build

```sh
node scripts/build-ghostty.mjs   # once, and after changing Ghostty/*.patch
scripts/build-app.sh             # .build/ProsperoDev.app
swift test                       # needs DEVELOPER_DIR pointing at Xcode
```

The development app has its own bundle id. Give it its own data with
`PROSPERO_RUST_HOME`; never point it at the installed app's folder.

## Package

```sh
scripts/package.sh               # daemon and app into dist/mac/Prospero.app, signed
APP_ID=ai.prospero.desktop.smoke OUT=/tmp/smoke scripts/package.sh --skip-daemon
python3 perf/package.py /tmp/smoke/Prospero.app [daemon of the version before]
```

Only `ai.prospero.desktop` uses `~/Library/Application Support/Prospero Rust` by itself, the folder of the
Electron app, and it does not run beside another copy. It is signed for this Mac, not notarized. Quit the old app
before replacing it: its terminals go on, and the new daemon takes them over.

## Try

```sh
scripts/try.sh                   # own daemon and data, apart from the installed app
```

## Browser

Pages are WebKit views in ordinary tabs and splits, as in iTerm2. Agents use
them through `prospero browser` and `prospero mcp browser`; the app serves both
on 127.0.0.1 and writes `daemon/browser-bridge.json`. Input is sent as events
straight to the page, so it also works on hidden pages, and `MainWindow` keeps
the keyboard where the user left it.

Limits compared with the Chromium version:

- `network` lists page loads, fetch, XHR and resources, not workers, preflights
  or every cross-site status. Results say `partial`. Web Inspector shows all.
- `console` misses workers and WebKit's own messages.
- `snapshot` computes roles and names itself; frames from other sites are only
  named. Clicking inside those needs a selector for the frame, or a handoff.
- WebKit pauses `requestAnimationFrame` on pages that are not on screen;
  timers continue. `tabs` reports `visible`.
- Web Inspector opens through WebKit settings that are not public API.

## Tools

The panel on the right shows the files, search and Git of the session's
project. What is open, unsaved edits included, belongs to the project folder
and is shared by its sessions and windows (`Tools/ProjectTools.swift`).

- Saving sends the version that was read; if the file changed on disk, the user chooses.
- Bytes other than the edits stay as they were: BOM, line ends, last newline.
  A file that is not UTF-8 is only shown.
- Git runs in the daemon, from the top of the repository.
- ⌘P opens a file, ⇧⌘P a session or project, ⇧⌘F searches the project.

Not as in the Electron app: a diff shows the changed blocks, not the whole
file, and wraps lines only in one column; two columns need a file area of
720 points. No folding, minimap, several cursors or language diagnostics.

## Measure

```sh
python3 perf/compare.py          # frame pacing, 20 MB drain, memory
python3 perf/interact.py         # real keys, live resize, daemon restart
python3 perf/workspace.py        # tabs, splits, palette, focus, exact screen text
python3 perf/switch.py           # blank frames while switching tabs
python3 perf/memory.py           # memory by kind with 1 and more terminals; needs no front window
python3 perf/dock.py             # Details, child sessions, tool tabs; like the next ones needs no front window
python3 perf/pages.py            # settings, phone, service, skills
python3 perf/providers.py        # accounts and model sources, with fake tools and a local provider
python3 perf/remote.py           # two apps, paired over a local relay
python3 perf/swarm.py            # swarms, with a fake agent
python3 perf/bots.py             # Bots, with a fake agent; never touches Feishu
python3 perf/botwork.py          # the daemon's queue of Bot requests, no app
python3 perf/chat-bench.py       # scrolling and resizing a long chat; needs BENCH=1 build
python3 perf/chat.py             # a whole conversation with a fake agent; also: history
python3 perf/tools.py            # files, search, Git; also: inside (needs BENCH=1 build, no screen)
python3 perf/browser.py          # every browser action through the real CLI and MCP server
```

All start and stop their own daemon in a temporary folder and take `dark|light zh|en` where it matters. The ones
built on `perf/ui.py` press controls through accessibility: the Mac must be unlocked but may be in use. The others
need the front window; run those one at a time on an idle Mac. `SHOTS=folder` keeps pictures. A BENCH build
draws `PROSPERO_BACKDROP=picture` behind the glass, since a picture of one window has nothing behind it.
Tests of the real daemon in `swift test` need `PROSPERO_TEST_DAEMON=path/to/prosperod-rs`.
