#!/bin/bash
# Control a running Pocket Reader from the shell.
#   scripts/pr.sh toggle                 same as the shortcut (read selection / stop)
#   scripts/pr.sh read "some text"       read the given text
#   scripts/pr.sh pause | stop           pause/resume, or stop
#   scripts/pr.sh speed 1.5              set the speed (1.0–2.0)
#   scripts/pr.sh back                   back one sentence
#   scripts/pr.sh words on|off           word reader panel
#   scripts/pr.sh login on|off           launch at login
#   scripts/pr.sh library [file]         show the library window, and add a file to it
set -euo pipefail
cmd="${1:-toggle}"; arg="${2:-}"
case "$cmd" in
  read) name=read-text ;; speed) name=set-speed ;; login) name=launch-at-login ;; words) name=word-reader ;; *) name="$cmd" ;;
esac
exec /usr/bin/swift -e '
import Foundation
let a = CommandLine.arguments
DistributedNotificationCenter.default().postNotificationName(.init("dev.pocketreader." + a[1]), object: a.count > 2 ? a[2] : nil, userInfo: nil, deliverImmediately: true)
' "$name" ${arg:+"$arg"}
