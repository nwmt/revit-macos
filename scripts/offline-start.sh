#!/bin/sh
# Runs a command with no internet for a Revit bottle set to network=offline (./revit set <year> network=offline):
# under macOS sandbox-exec, which refuses every outgoing connection except to this Mac itself (localhost), for the
# command and everything it starts. The Revit app runs it from its copy in <bottle>/revit-macos; ./revit debug from here.
# Usage: offline-start.sh <CrossOver dir> <bottle path> <year> <command…>
# A wineserver that runs already did not start under the limit, and the Windows programs it starts later (the licensing
# services) would not be under it either: with no Revit of that year in the bottle it is stopped first; with one, the
# command does not run and a dialog says so. Exit 1 without running the command when the bottle cannot be stopped.
# Plain sh: the Revit app runs it with /bin/sh, outside the repo.
[ $# -ge 4 ] || { echo "usage: offline-start.sh <CrossOver dir> <bottle path> <year> <command…>" >&2; exit 2; }
CX="$1"; B="$2"; Y="$3"; shift 3
PROFILE='(version 1)(allow default)(deny network-outbound (remote ip "*:*"))(allow network-outbound (remote ip "localhost:*"))'
say() { /usr/bin/osascript -e "display alert \"Revit $Y\" message \"$1\"" >/dev/null 2>&1 & echo "$1" >&2; }
RB="$(cd "$B" 2>/dev/null && pwd -P)" || { say "No bottle at $B."; exit 1; }
revit_here() { # a Revit.exe of that year with files open in this bottle (lsof prints real paths)
  for p in $(/usr/bin/pgrep -f "Autodesk.Revit $Y.Revit\.exe" 2>/dev/null); do
    case "$(/bin/ps -o args= -p "$p" 2>/dev/null)" in *"winewrapper.exe --run -- "*) continue ;; esac
    /usr/sbin/lsof -p "$p" -Fn 2>/dev/null | /usr/bin/grep -qF "n$RB/" && return 0
  done
  return 1
}
server_up() { WINEPREFIX="$B" "$CX/bin/wineserver" -k0 2>/dev/null; }
if server_up; then
  if revit_here; then say "Revit is already running. Quit it, then start it again to work without internet."; exit 1; fi
  WINEPREFIX="$B" "$CX/bin/wineserver" -k 2>/dev/null
  i=0; while server_up; do
    i=$((i + 1)); [ $i -le 40 ] || { say "Revit could not start without internet: the bottle did not stop. Quit CrossOver and try again."; exit 1; }
    sleep 0.5
  done
fi
[ -x /usr/bin/sandbox-exec ] || { say "This Mac has no /usr/bin/sandbox-exec: Revit cannot start without internet."; exit 1; }
exec /usr/bin/sandbox-exec -p "$PROFILE" "$@"
