# Native iOS app: plan

Decided 2026-12-25: the iPhone and iPad app is rewritten in SwiftUI, on the
data layer the Mac app already has (`apps/mac/Sources/ProsperoKit`). The React
Native app in `apps/mobile` stays as it is for Android; nothing in it is
touched. What the app has to do is listed in `docs/native-ios-parity.md`.

Everything below about the protocol comes from reading the source on that day,
not from running it. `conn` is `apps/mobile/src/lib/connection.ts`, `schemas`
is `packages/protocol/src/schemas.ts`, `server` is
`apps/daemon-rs/src/server.rs`.

## Where things go

- `apps/mac/Sources/ProsperoKit` stays the one data layer, built for macOS and
  iOS. Checked by building it for the iOS simulator: one thing does not
  compile, `DaemonProcess` in `Workbench.swift` (it starts the local daemon
  with `Process`). It moves behind `#if os(macOS)`.
- `apps/ios` holds the app: SwiftUI, iOS 17 at least (ProsperoKit uses
  Observation). Same bundle identifier as today, `com.linn0x.prospero.remote`,
  so that the Keychain items of the installed app stay readable.
- The phone never talks HTTP to a daemon. It speaks the remote protocol over a
  web socket, directly (`ws://<addr>:<port>/ws`) or through the relay
  (`wss://…/v1/client`).

## What ProsperoKit already does for a phone

`Remote.swift`, `RemoteCrypto.swift` and `RemoteLink.swift` are a client of
that protocol (the Mac uses them to reach another computer):

- pairing codes (`prospero://pair?d=<base64url JSON>`) and the host identifier
- the handshake and encryption (NaCl box, counted nonces), version 16 only;
  proven against the phone's own vectors in `remoteCryptoMatchesThePhone`
- racing the direct addresses and the relay, reconnecting, the heartbeat
- terminals (attach, input, resize, acknowledge, resume) and folder listing;
  proven against a real daemon in `remoteTerminal`

What it lacks:

1. A public way to send any request and receive any event over the encrypted
   channel. `send`, the message type and the channel are internal, and only
   terminal sessions are kept. Everything else waits for this.
2. A reducer for conversations: `chat.snapshot` and `agent.event` have another
   shape than the timeline the Mac reads over HTTP.
3. The full session (the wire says `cwd`, `archived`, `waiting_approval`).
4. Connection modes, the last good address, the longer relay time-out (15 s),
   reconnecting on return to the foreground, round-trip time, a diagnosis, the
   queue of 50 while offline.
5. A list of hosts without AppKit (`Sources/Prospero/Remotes.swift` is the Mac
   app's and only a reference), and reading the pairings the Expo app stored.
6. `clientInfo.platform` says "desktop"; a phone says "ios".

Models and request bodies for accounts, model sources, Bots, files and Git are
the same over both transports, but their methods are tied to `DaemonClient`.

## The messages

Flat JSON with `type`; most requests carry `requestId`. File and Git replies
are matched by session and path. `chat.send` and replies to approvals have no
answer of their own.

- Connection: `hello` → `hello.ok` (up to 100 active and 20 archived sessions,
  capabilities); `connection.ping` → `connection.pong`; pushed `error`
- Sessions: no list request, `session.state` is pushed and merged by revision;
  `session.create` → `.result`; `session.attach`, `.detach`; `session.history`;
  `session.archive`, `.resume`, `.native-candidates` →
  `session.lifecycle.result`; `session.fork`; `session.interrupt`, `.kill`;
  `approval.policy.set`
- Conversation: `chat.send` (text, attachments, delivery auto / queue /
  steer); `chat.queue.remove`, `.guide`; `tool.output.get`;
  `chat.attachment.get` → chunks of 192 KiB; received `chat.snapshot` (at most
  400 records) and `agent.event` (user.message, text.delta, reasoning.delta,
  tool.start, tool.end, permission.request / auto / resolved,
  question.request / resolved, subagent.started / updated, trajectory.record,
  turn.end, agent.error). `text.delta` may carry the whole text with
  `replace: true`. There is no paging of older history.
- Approvals: `permission.respond`, `question.respond`; `subagent.send`,
  `subagent.history.get`
- Models: `launch.models.get`, `agent.models.get`, `agent.modes.get`,
  `agent.model.set`, `agent.mode.set`, `agent.compact`
- Accounts: `agent.accounts.list`, `agent.account.*`, `usage.get`,
  `model.source.action`
- Bots: `bot.action` → `bot.result`; pushed `bots.changed`;
  `conversation.search`
- Files: `workspace.list`, `workspace.summary`, `fs.list`, `fs.read`,
  `fs.get`, `fs.write`, `fs.put`, `fs.mkdir`, `fs.remove`, `fs.rename`
- Git: `git.status`, `git.diff`, `git.stage`, `git.discard`, `git.commit`
- Terminal: `term.input`, `term.resize`, `term.ack`; received `term.snapshot`,
  `term.output`. Output stops after 2048 unacknowledged sequence numbers.
  Closing and deleting are `session.kill`; restarting is a new
  `session.create`.
- Orchestration: about twenty `orchestration.*` messages

Served but never sent by the React Native app: `schedule.*`, `swarm.action`,
`git.history`, `agent.account.api.models.get`, `agent.account.config.get/set`.

## Faults found while reading (not reproduced)

- The daemon pushes `swarm.changed` to every phone. The React Native app does
  not know the type, fails to parse it and gives up the connection for good
  (server:1285, schemas:2730, conn:826). The Swift client ignores what it does
  not know.
- `chat.complete` (suggestions for `/` and `@`) has no handler in the Rust
  daemon; the phone waits eight seconds for nothing (conn:2032).
- "Always allow" is treated like "once" (server:2317).
- `tool.output` returns the first page only.
- Creating folders works everywhere but is announced only on Windows
  (server:1450).

## Order of work

1. ProsperoKit builds for iOS; a public request and event layer over the
   remote link, tested against a real daemon as `remoteTerminal` is.
2. `apps/ios`: the project, pairing (code, link, camera), the list of
   computers, connection state. Reads the pairings of the installed app.
3. Home in 编码 mode: workspaces and sessions from `session.state`.
4. Conversation: reducer, rendering (the Mac app's Markdown and mathematics
   are in ProsperoKit and SwiftMath), composer, approvals, questions.
5. Terminal. libghostty on iOS is not known to work (`build-ghostty.mjs` has no
   iOS target); the known way is xterm.js in a web view, as today.
6. New session, models, accounts and model sources.
7. Files, preview, Git.
8. 助理 mode (Bots).
9. Orchestration; settings; voice (the Swift core of
   `modules/prospero-mixed-speech` without Expo).

Each step is checked in the simulator against an isolated daemon with the fake
agent, never against the user's own.

## Open

- Lowest iOS: 17 (Observation) or 26 (Liquid Glass and the two-language
  speech recognizer without fallbacks)?
- Must daemons older than protocol 16 be reachable?
- Whether libghostty can replace the web view on iOS.
- Whether the installed app's Keychain items can be read as they are
  (expo-secure-store's naming was not checked).
