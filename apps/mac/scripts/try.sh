#!/bin/zsh
# Opens the development app with its own daemon and data, apart from the
# installed Prospero. Quit the app to stop the daemon; its sessions keep running.
set -e
cd "${0:A:h}/.."
export PROSPERO_RUST_HOME=${PROSPERO_RUST_HOME:-$HOME/Library/Application Support/Prospero Native Dev}
case ${PROSPERO_RUST_HOME:A:t} in "Prospero"|"Prospero Rust") echo "This is the installed app's data. Choose another folder."; exit 1;; esac
DAEMON=${PROSPERO_RUST_BINARY:-$PWD/../../target/release/prosperod-rs}
[ -x .build/ProsperoDev.app/Contents/MacOS/Prospero ] || scripts/build-app.sh
mkdir -p -m 700 "$PROSPERO_RUST_HOME"
"$DAEMON" serve --data-dir "$PROSPERO_RUST_HOME/daemon" >/dev/null 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null; wait $PID 2>/dev/null' EXIT INT TERM
.build/ProsperoDev.app/Contents/MacOS/Prospero
