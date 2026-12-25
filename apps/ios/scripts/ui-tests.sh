#!/bin/zsh
# ui-tests.sh <simulator id> [test name]: runs the UI flows against a test daemon.
# Start the daemon first: python3 scripts/test-daemon.py <empty folder>, and pass that folder as DAEMON.
set -e
cd "$(dirname "$0")/.."
: ${DAEMON:?the folder given to test-daemon.py} ${1:?a simulator id}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
shots=${SHOTS:-$(mktemp -d)}
xcodegen generate >/dev/null
# A pairing code works once and every test pairs as a new phone.
codes="$(for i in {1..12}; do python3 scripts/pairing-code.py "$DAEMON"; done | tr '\n' ' ')"
TEST_RUNNER_PAIR="$codes" TEST_RUNNER_SHOTS="$shots" xcodebuild -project Prospero.xcodeproj -scheme Prospero -destination "id=$1" -skipPackagePluginValidation -skipMacroValidation \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 150 ${2:+-only-testing:ProsperoUITests/Flows/$2} test | grep -E "error:|Test Case.*(passed|failed)|TEST (SUCC|FAIL)"
echo "pictures: $shots"
