#!/bin/bash
# Rebuild and relaunch the local macOS app.
# Usage: Scripts/compile_and_run.sh [debug|release]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CONF="${1:-debug}"
APP_BUNDLE="${KUMONE_APP_BUILD_DIR:-$ROOT/.build/app}/cloudnet.app"

# Both names share one player and one library. Let the previous instance save
# its queue and listening history before the build replaces the bundle.
xcrun swift - <<'SWIFT'
import AppKit
let instances = NSRunningApplication.runningApplications(withBundleIdentifier: "sb.moe.kumone")
for instance in instances { instance.terminate() }
let deadline = Date().addingTimeInterval(10)
while instances.contains(where: { !$0.isTerminated }) {
    if Date() >= deadline {
        FileHandle.standardError.write(Data("Please quit the running music player before relaunching.\n".utf8))
        exit(1)
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
}
SWIFT

"$SCRIPT_DIR/build-app.sh" "$CONF"
open "$APP_BUNDLE"

for _ in $(seq 1 20); do
  sleep 0.2
  if pgrep -x cloudnet >/dev/null 2>&1; then
    echo "cloudnet is running."
    exit 0
  fi
done
echo "ERROR: cloudnet did not stay running — check Console.app for crash logs." >&2
exit 1
