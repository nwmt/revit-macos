#!/usr/bin/env bash
# Runs install and add-in steps in a bottle.
# Usage: ./scripts/run-steps.sh <year> <bottle> [step…]
#   without steps: the year's STEPS (scripts/profiles/<year>.sh); ./revit addins passes ADDIN_STEPS
#   REVIT_LANG=en-US (default) | ru-RU — Revit's interface language; ODIS_PKGS="A|B" — other packages for step pkgs
# Each step is a function step_<name> in scripts/steps/*.sh. Its output goes to <run folder>/<step>.log; the run folder
# is RUN_DIR (install.sh passes it) or a new logs/<bottle>/<time>-<RUN_KIND or steps>/. One line per step goes to
# summary.txt, failed steps to failed.txt. A failed critical step (CRITICAL, and the profile's CRITICAL_EXTRA) stops the
# run and leaves the file stopped in the run folder: the steps after it need it, and install.sh makes no apps. A run of
# its own (not under install.sh) ends with a line in the bottle's run record (runlog_append in scripts/lib/common.sh).
# Exit: 0 all done, 1 a step failed or the run was stopped (TERM/HUP after the current step), 2 bad arguments.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/lib/common.sh"; . "$ROOT/scripts/lib/wine.sh"; . "$ROOT/scripts/lib/shims.sh"
for _f in "$ROOT"/scripts/steps/*.sh; do . "$_f"; done; unset _f
. "$ROOT/scripts/lib/addins.sh"
top_result() { # $1 = result: the run's result when this runner is ./revit's child (under install.sh, install.sh sets it)
  [ -n "${INSTALL_PARENT:-}" ] && return 0
  result_set failed_steps "$(tr '\n' ' ' 2>/dev/null < "$RUN_DIR/failed.txt" | sed 's/ $//')"; result_set result "$1"
}
CRITICAL="netfx vc dotnet licensing svcshim rvt"                              # the steps after these need them
NEEDS_INSTALLER="vc netfx dotnet licensing idmgr adsso rvt rcl ret materials pkgs asc register" # these read the unpacked installer

[ $# -ge 2 ] || usage_die "Usage: scripts/run-steps.sh <year> <bottle> [step…]"
YEAR_ARG="$1"; NAME_ARG="$2"; shift 2
load_profile "$YEAR_ARG" || usage_die "Revit $YEAR_ARG is not supported yet. Supported: ${REVIT_SUPPORTED[*]}."
revit_bottle_name_ok "$NAME_ARG" \
  || usage_die "Bottle name may contain only letters, digits, - and _, and cannot be \"default\": \"$NAME_ARG\""
LIST=("$@"); [ ${#LIST[@]} -gt 0 ] || LIST=(${STEPS[@]+"${STEPS[@]}"})
[ ${#LIST[@]} -gt 0 ] || usage_die "There are no steps to run for Revit $YEAR."
for s in "${LIST[@]}"; do declare -F "step_$s" >/dev/null || usage_die "Unknown step: $s"; done
if [ ${#RICHEDIT[@]} -eq 0 ]; then   # Microsoft's RichEdit and tlbpin over Wine's own: text would mix the two
  for s in "${LIST[@]}"; do
    case "$s" in richedit|tlbpin) usage_die "Revit $YEAR uses Wine's own RichEdit: step $s is not for it." ;; esac
  done
fi
CRITICAL+=" $CRITICAL_EXTRA"

lock_take "run-steps.sh $YEAR $NAME_ARG ${LIST[*]}"
bottle_guard must_exist "$YEAR" "$NAME_ARG"
wine_init "$NAME_ARG"
DIST="$(revit_dist "$YEAR")"; RD="$(revit_dir_unix "$B" "$YEAR")"; LANG_UI="${REVIT_LANG:-en-US}"
for s in "${LIST[@]}"; do
  case " $NEEDS_INSTALLER " in *" $s "*)
    RUNLOG_EXTRACTED="$(revit_extracted "$YEAR")"
    [ -f "$DIST/setup.xml" ] || [ -f "$DIST/Setup.ini" ] \
      || die "No unpacked Revit $YEAR installer in installers/extracted/revit$YEAR (step $s). Run: ./scripts/unpack-revit.sh $YEAR" ;;
  esac
done
if [ -z "${RUN_DIR:-}" ] || [ ! -d "$RUN_DIR" ]; then
  RUN_DIR="$(run_dir_new "$NAME" "${RUN_KIND:-steps}")" || die "Cannot create a log folder in $(tilde "$DATA/logs")."
fi
export RUN_DIR
[ -n "${INSTALL_PARENT:-}" ] || result_set log_dir "$RUN_DIR"
# Wine's working folder is the script's: relative MSI paths (INSTALLDIR without Setup.exe) would land there
cd "$B/drive_c" || die "Cannot enter $(tilde "$B/drive_c")."
echo ">> Revit $YEAR → bottle $NAME, logs: $(tilde "$RUN_DIR")"
# the run record of a run of its own, from the first step on, also after a critical step or a stop (install.sh writes one)
[ -n "${INSTALL_PARENT:-}" ] || { RUNLOG_KIND="${RUN_KIND:-steps}"; RUNLOG_REQUESTED="${LIST[*]}"; trap 'runlog_exit $?' EXIT; }

failed=0; rm -f "$RUN_DIR/steps-ended"
for s in "${LIST[@]}"; do
  stop_check
  rm -f "$RUN_DIR/.detail" "$RUN_DIR/.skip"; t0=$SECONDS
  emit step id "$(json_str "$s")" state "$(json_str running)"
  ( "step_$s" ) >>"$RUN_DIR/$s.log" 2>&1 </dev/null; rc=$?
  text="$(cat "$RUN_DIR/.detail" 2>/dev/null)"; code=$rc
  if [ $rc = 0 ] && [ -f "$RUN_DIR/.skip" ]; then code=skip; text="$(cat "$RUN_DIR/.skip")"; fi
  [ $rc = 0 ] || text="${text:+$text; }see $(tilde "$RUN_DIR/$s.log")"
  say "$s" "$code" "$text ($((SECONDS - t0)) s)"
  case "$code" in 0) st=done ;; skip) st=skipped ;; *) st=failed ;; esac
  emit step id "$(json_str "$s")" state "$(json_str "$st")" detail "$(json_str "$text")"
  [ $rc = 0 ] && continue
  emit_error "$s" "$(grep -v '^[[:space:]]*$' "$RUN_DIR/$s.log" 2>/dev/null | tail -5)"   # the step's own words, for the app
  echo "$s" >> "$RUN_DIR/failed.txt"; failed=1
  case " $CRITICAL " in *" $s "*)
    touch "$RUN_DIR/stopped"; echo "!! Step $s failed, and the steps after it need it: stopped." >&2; top_result failed; exit 1 ;;
  esac
done
rm -f "$RUN_DIR/.detail" "$RUN_DIR/.skip"
stop_check
: > "$RUN_DIR/steps-ended"   # every step ran: install.sh goes on past failed fixes only then
top_result "$([ $failed = 0 ] && echo ok || echo partial)"; exit $failed
