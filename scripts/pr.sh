#!/bin/bash
# Control a running Pocket Reader from the shell.
#   scripts/pr.sh toggle            same as the shortcut (read selection / stop)
#   scripts/pr.sh read "some text"  read the given text
#   scripts/pr.sh speed 1.5         set the speed (1.0–2.0)
set -euo pipefail
cmd="${1:-toggle}"; arg="${2:-}"
exec /usr/bin/swift -e '
import Foundation
let a = CommandLine.arguments
DistributedNotificationCenter.default().postNotificationName(.init("dev.pocketreader." + a[1]), object: a.count > 2 ? a[2] : nil, userInfo: nil, deliverImmediately: true)
' "$( [ "$cmd" = read ] && echo read-text || ([ "$cmd" = speed ] && echo set-speed || echo "$cmd"))" ${arg:+"$arg"}
