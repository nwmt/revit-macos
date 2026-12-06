#!/usr/bin/env bash
# Starts Revit <year> in a bottle with a log (./revit debug) and waits until Revit has its files open (at most 60 s),
# so ./revit sees it as running before the lock is free again. Revit itself runs without the lock. It writes the mark of
# ./revit start, so nothing starts a second Revit meanwhile; the mark stays when Revit is only slow. Exit code 75: the lock is busy.
# Usage: ./scripts/launch.sh <year> <bottle> [backend: default|d3dmetal|dxmt|wined3d|dxvk] [file.rvt/.rfa, Windows path]
# A bottle set to network=offline starts with no internet (scripts/offline-start.sh).
# Logs: logs/<bottle>/<time>-debug/ (stdout.log, wine.cxlog, pid). CX_DEBUGMSG=… changes the Wine channels.
# Revit's journals: drive_c/users/crossover/AppData/Local/Autodesk/Revit/Autodesk Revit <year>/Journals
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; . "$ROOT/scripts/lib/common.sh"; . "$ROOT/scripts/lib/wine.sh"
[ $# -ge 2 ] || usage_die "Usage: scripts/launch.sh <year> <bottle> [backend] [file]"
load_profile "$1" || usage_die "Revit $1 is not supported yet. Supported: ${REVIT_SUPPORTED[*]}."
revit_bottle_name_ok "$2" || usage_die "Bottle name may contain only letters, digits, - and _: \"$2\""
BE="${3:-default}"; FILE="${4:-}"
lock_take --busy-exit 75 "launch.sh $YEAR $2"
bottle_guard must_exist "$YEAR" "$2"
# an install that did not finish starts nothing, as ./revit start; here under the lock, before anything is written
[ ! -e "$(bottle_path "$2")/revit-macos/not-ready" ] || die "The install of Revit $YEAR in $2 did not finish. Run ./revit rebuild $YEAR$(bottle_sfx "$2" "$YEAR") or ./revit rollback $YEAR$(bottle_sfx "$2" "$YEAR")."
# a bottle set to network=offline (./revit set): the whole run again under scripts/offline-start.sh (no internet), as
# the Revit app does. Under the lock: the run inherits it (fd 9), and the mode cannot change meanwhile. A mode file that
# says anything but online counts as offline, as in the Revit app
NF="$(bottle_path "$2")/revit-macos/network"
if [ -z "${REVIT_OFFLINE_RUN:-}" ] && in_list network ${STEPS[@]+"${STEPS[@]}"} && [ -e "$NF" ] \
   && [ "$(cat "$NF" 2>/dev/null)" != online ]; then
  exec /bin/sh "$ROOT/scripts/offline-start.sh" "$CX" "$(bottle_path "$2")" "$YEAR" \
    /usr/bin/env REVIT_OFFLINE_RUN=1 /bin/bash "$ROOT/scripts/launch.sh" "$@"
fi
wine_init "$2"
MARK="$B/revit-macos/open-start"   # the mark of ./revit start and open: a button or a file now must not make a second Revit
! revit_attempt_fresh "$MARK" || die "Revit $YEAR is starting. Wait for it, or quit it, then try again."
mkdir -p "$(dirname "$MARK")" && date +%s > "$MARK" || die "Cannot write in $(tilde "$(dirname "$MARK")")."
RUN_DIR="$(run_dir_new "$NAME" debug)" || die "Cannot create a log folder in $(tilde "$DATA/logs")."
cd "$B/drive_c" || die "Cannot enter $(tilde "$B/drive_c")."
[ "$BE" = default ] || export CX_GRAPHICS_BACKEND="$BE"
# the bottle's wineserver under watch-server, as the Revit app starts it: its log and how it ends
/usr/bin/perl "$ROOT/scripts/watch-server.pl" "$CX" "$B" </dev/null >/dev/null 2>&1 7>&- 8>&- 9>&-
# fd 9 closed on the backgrounded call itself: the subshell that runs the function would keep the lock until Revit quits
CX_LOG="$RUN_DIR/wine.cxlog" CX_DEBUGMSG="${CX_DEBUGMSG:-err,+seh}" \
  w_nowait "C:\\Program Files\\Autodesk\\Revit $YEAR\\Revit.exe" ${FILE:+"$FILE"} >"$RUN_DIR/stdout.log" 2>&1 </dev/null 7>&- 9>&- &
WPID=$!
echo "$WPID" > "$RUN_DIR/pid"
wait_s="${REVIT_LAUNCH_WAIT:-60}"   # tests only: a shorter wait
for i in $(seq 1 "$wait_s"); do
  revit_running "$B" "$YEAR" && break
  if [ -n "$WPID" ] && ! kill -0 "$WPID" 2>/dev/null; then   # Wine came back: a failure is known now, 0 only says it handed over
    wait "$WPID"; rc=$?; WPID=""
    [ "$rc" = 0 ] || revit_running "$B" "$YEAR" || { rm -f "$MARK"; die "Revit $YEAR did not start (exit code $rc). Logs: $(tilde "$RUN_DIR")"; }
  fi
  sleep 1
done
if revit_running "$B" "$YEAR"; then echo "Revit $YEAR started (backend $BE). Logs: $(tilde "$RUN_DIR")"
else echo "Revit $YEAR has not opened yet after $wait_s s. Logs: $(tilde "$RUN_DIR")"; fi
