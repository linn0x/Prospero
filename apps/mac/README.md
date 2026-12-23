# Prospero for macOS

The native replacement for `apps/desktop`. AppKit and SwiftUI on top of the
Rust daemon; no Electron, Node or web views. Until the parity lists are done,
the Electron app remains the one people use.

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

## Measure

```sh
python3 perf/compare.py          # frame pacing, 20 MB drain, memory
python3 perf/interact.py         # real keys, live resize, daemon restart
```

Both start and stop their own daemon in a temporary folder.
