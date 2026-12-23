# Native macOS app plan

Decided 2026-12-23: replace the Electron desktop app with a fully native Swift
app in one step, and stop the Windows desktop app. The Electron app stays in
use until the native one passes the gates below. The daemon, its API, the
mobile client and the daemon's own Windows support are not affected.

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
- Daemon API changes are additive only: the Electron and mobile clients use it.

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

## Order

1. Data layer: daemon client, event stream, reconnect; models tested against
   recorded daemon responses.
2. Workspace: windows, sidebar, tabs, recursive split tree, terminal, menus,
   command palette, new session. **Gate:** no dropped frames, no blank frame on
   switch, focus returns after every overlay, held shortcuts fire once, memory
   and drain compared with Rex and Electron under the same conditions.
3. Chat, approvals, files, Git, diff. Stress a long, streaming session first.
4. Settings, accounts, model sources, devices, relay, remote hosts.
5. Orchestration, bots, swarm, skills, built-in browser.
6. Data migration, packaging with the existing bundle id and certificate, swap.
   Then delete Electron and the Windows desktop build.
