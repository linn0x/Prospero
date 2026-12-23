#!/bin/zsh
# Opens the development app with its own daemon and data, apart from the
# installed Prospero. The app starts and stops the daemon; its sessions keep running.
set -e
cd "${0:A:h}/.."
export PROSPERO_RUST_HOME=${PROSPERO_RUST_HOME:-$HOME/Library/Application Support/Prospero Native Dev}
case ${PROSPERO_RUST_HOME:A:t} in "Prospero"|"Prospero Rust") echo "This is the installed app's data. Choose another folder."; exit 1;; esac
DAEMON=${PROSPERO_RUST_BINARY:-$PWD/../../target/release/prosperod-rs}
[ -x .build/ProsperoDev.app/Contents/MacOS/Prospero ] || scripts/build-app.sh
mkdir -p -m 700 "$PROSPERO_RUST_HOME"
export PROSPERO_APP_DAEMON=${DAEMON:A}
.build/ProsperoDev.app/Contents/MacOS/Prospero
