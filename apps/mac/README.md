# Prospero for macOS

The native Mac app; it replaced the Electron one (last in `26512c96`). AppKit and SwiftUI on top of the
Rust daemon; no Electron or Node. Only the built-in browser may use WebKit. Until the parity lists are done,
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

## Try

```sh
scripts/try.sh                   # own daemon and data, apart from the installed app
```

## Measure

```sh
python3 perf/compare.py          # frame pacing, 20 MB drain, memory
python3 perf/interact.py         # real keys, live resize, daemon restart
python3 perf/workspace.py        # tabs, splits, palette, focus, exact screen text
python3 perf/switch.py           # blank frames while switching tabs
```

All start and stop their own daemon in a temporary folder.
