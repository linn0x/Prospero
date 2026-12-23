# Native macOS app plan

Decided 2026-12-23: replace the Electron desktop app with a fully native Swift
app in one step, and stop the Windows desktop app. The Electron app and the
Windows desktop build were removed from the tree on 2026-12-23 without a data
migration: remote computers must be paired again and unsent chat drafts are not
carried over. The last commit with them is `26512c96`; the installed app keeps
working until the native one replaces it.

## Architecture

- `ProsperoKit`: protocol, daemon client, models. No AppKit; unit tested.
- `Prospero`: the app. AppKit for windows, splits, terminal and long lists;
  SwiftUI for forms and settings.
- App-wide state (sessions, projects, daemon) is separate from per-window
  layout (tabs, split tree, focus), so more than one window works from the start.
- Terminal: the daemon's stream is parsed by libghostty in process. A small
  patch adds an IO backend without a child process, which removes the
  `login -> relay -> socket -> PTY` hops the Electron app needs. Network,
  parsing and acknowledgement run off the main thread.
- Daemon API changes are additive only: the installed Electron and mobile clients use it.

## Spike result (2026-12-23, M5, 60 Hz display, 80x24)

| | Dropped frames of 300 | 20 MB drain | App memory |
|---|---|---|---|
| Native spike | 0 | 269-285 ms | 111-117 MB |
| Electron | 0 | 286-295 ms | about 500 MB, all processes |
| Rex 1.0.1 | 0 | 137-138 ms | 116 MB |

Memory was not measured with the same number of open sessions. 120 Hz cannot
be tested on this display. The 99x28 and 80x24 native runs are both included.

The remaining drain time is in the daemon, not the client. One `prospero-pty`
thread parses the screen model and writes the replay journal in series, and is
about 86% busy during a drain, more than half of it in the screen model. Work
item: run them apart, keeping a snapshot exact for its sequence number.

Typing, live resize and recovery from a killed daemon (114 ms) pass in
`perf/interact.py`.

## Workspace gate (2026-12-23, same machine)

| Check | Result |
|---|---|
| Dropped frames of 300 | 0 |
| Blank frames over 180 tab switches, first visits included | 0 |
| 20 MB drain | 213-243 ms (journal moved to its own thread) |
| App memory, 1 / 3 live terminals | 92 / 163 MB |
| Held shortcuts, focus after palette and sidebar, exact screen text | pass |

Open: Rex drains in about 138 ms; the daemon's screen model is what remains.
Memory was not compared with Rex at the same number of terminals.

Those 92 / 163 MB came from a smaller window: the test did not set its size then.
Each terminal keeps up to three pictures of its area, so memory follows the window.
The same build and the present one, by `perf/memory.py` (1 / 3 / 8 terminals, MB):

| Window | `26512c96` | After chat and tools | Hidden terminals keep one picture |
|---|---|---|---|
| 1180x760 | 122 / 213 / 442 | 122 / 211 / - | 123 / 172 / 293 |
| 900x600 | 106 / 165 / - | 108 / 173 / - | 108 / 146 / - |

A terminal's grid changes only when the session's resize arrives in its output
stream. A window resize merely requests one. Drawing a snapshot at another
width than it was made for puts text in the wrong place.

## Order

Steps 1 to 5 are built, and so is packaging (`apps/mac/scripts/package.sh`).
`docs/native-mac-parity-ui.md` marks what was built, dropped or is still
missing. There is no data migration beyond using the same daemon folder.
Not tried yet: a real Codex or DeepSeek conversation, a real phone or second
computer, Feishu, and real accounts.

1. Data layer: daemon client, event stream, reconnect; models tested against
   recorded daemon responses.
2. Workspace: windows, sidebar, tabs, recursive split tree, terminal, menus,
   command palette, new session. **Gate:** no dropped frames, no blank frame on
   switch, focus returns after every overlay, held shortcuts fire once, memory
   and drain compared with Rex and Electron under the same conditions.
3. Chat, approvals, files, Git, diff. Stress a long, streaming session first.
4. Settings, accounts, model sources, devices, relay, remote hosts.
5. Orchestration, bots, swarm, skills. The built-in browser is built; see
   `apps/mac/README.md` for its limits.
6. Data migration, packaging with the existing bundle id and certificate, swap.
