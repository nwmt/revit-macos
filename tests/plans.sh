#!/usr/bin/env bash
# Plan snapshots and install.sh runs, in a sandbox: a copy of the repo, a fake HOME, no or a fake CrossOver.
#   ./revit check <year> (no CrossOver, no installers) prints the plan and the steps: compared with tests/plans/<year>.txt.
#   UPDATE=1 tests/plans.sh rewrites those files after a deliberate change — review the diff.
#   install.sh runs for real with stub actions: arguments with spaces, a failed action, failed steps after Revit.exe.
# Runs under /bin/bash 3.2. Nothing real is touched.
set -uo pipefail
# every control variable of the engine: none of the caller's may reach the sandbox (a REVIT_DATA or REVIT_SOURCE_LIST
# could point at real folders); tests set what they need after this
CLEAN_ENV=(-u REVIT_DATA -u REVIT_LOCK_DIR -u SHIMS_DIR -u REVIT_BUNDLED -u REVIT_EVENTS_FD -u REVIT_RUN_ID -u REVIT_RUN_CTX
  -u REVIT_ACCEPT_EULA -u REVIT_SOURCE_LIST -u REVIT_REUSE_EXTRACTED -u REVIT_REEXTRACT -u REVIT_UNPACK_AGAIN
  -u REVIT_FOR_BOTTLE -u INSTALL_PARENT -u W_CACHE -u SHIMS_FROM_SOURCE -u RUN_DIR -u RUN_KIND -u CX_RECREATE
  -u INSTALL_DRYRUN -u REVIT_LANG -u ODIS_PKGS -u REVIT_THEME -u REVIT_DEFAULTS -u REVIT_YEAR -u SMOKE_TIMEOUT -u SMOKE_START_WAIT
  -u SMOKE_STALL -u SMOKE_WORKER_WAIT -u SMOKE_POLL -u SMOKE_PREP_TIMEOUT -u REVIT_CX_TMP
  -u REVIT_RETINA -u REVIT_KEYS -u SETTINGS_SAVE_WAIT)
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)" && [ -d "$TMP" ] || { echo "mktemp failed" >&2; exit 1; }
TOP="$(cd "$TMP" && pwd -P)" || exit 1
T="$TOP/sand box"; R="$T/repo"; H="$T/home"; CXF="$T/cx"
BOTTLES="$H/Library/Application Support/CrossOver/Bottles"
trap 'rm -rf "$TOP"' EXIT
n=0; fails=0
ok()   { n=$((n + 1)); echo "ok   $1"; }
fail() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $1"; printf '%s\n' "${2:-}" | sed 's/^/     /'; }
reset() {
  rm -rf "$T"; mkdir -p "$R" "$H" "$BOTTLES"
  cp -R "$REPO/revit" "$REPO/install.sh" "$REPO/scripts" "$REPO/tools" "$R/"
}

# ---- snapshots ----
for y in 2020 2023 2024 2025 2026 2027; do
  reset
  out="$(cd / && env "${CLEAN_ENV[@]}" HOME="$H" REVIT_CX="$T/no-crossover" /bin/bash "$R/revit" check "$y" 2>&1 | sed -n '/^Plan:/,$p')"
  if [ "${UPDATE:-0}" = 1 ]; then printf '%s\n' "$out" > "$REPO/tests/plans/$y.txt"; ok "plan $y written"
  elif [ "$out" = "$(cat "$REPO/tests/plans/$y.txt")" ]; then ok "plan $y"
  else fail "plan $y" "$(diff <(printf '%s\n' "$out") "$REPO/tests/plans/$y.txt")"; fi
done

# ---- what the app shows of a year: the profile against the docs ----
for y in 2020 2021 2023 2024 2025 2026 2027; do
  # shellcheck disable=SC1090
  (STATUS=""; TESTED=""; GAPS=""; . "$REPO/scripts/profiles/$y.sh"
   case "$STATUS" in works) w="Works" ;; mostly) w="Mostly works" ;; untested) w="Not tested" ;; *) exit 1 ;; esac
   row="$(grep -F "| [$y](versions/$y.md) |" "$REPO/README.md")"
   sed -n 3p "$REPO/versions/$y.md" | grep -qF "$w** on $TESTED" && grep -qF "$w | $TESTED | $GAPS |" <<<"$row") \
    && ok "profile $y fits its version page and the README" || fail "profile $y: STATUS, TESTED or GAPS differ from versions/$y.md or the README"
done

# ---- install.sh, run for real with stub actions ----
prep() { # preflight passes: fake CrossOver and tools, an unpacked installer, msls31.dll; every action is a stub
    reset; mkdir -p "$CXF/bin" "$T/bin" "$R/installers/extracted/revit2024" "$R/installers/extracted/revit2020" \
      "$R/installers/extracted/revit2027" "$R/installers/extracted/revit2026" "$R/installers/extracted/revit2025" "$R/installers/extracted/revit2023" "$R/installers/extracted/revit2021" "$R/installers/redist/win7sp1/x64"
    echo '<Setup/>' > "$R/installers/extracted/revit2020/setup.xml"; echo '<Setup/>' > "$R/installers/extracted/revit2027/setup.xml"
    echo '<Setup/>' > "$R/installers/extracted/revit2026/setup.xml"; echo '<Setup/>' > "$R/installers/extracted/revit2025/setup.xml"
    echo '<Setup/>' > "$R/installers/extracted/revit2023/setup.xml"; echo '<Setup/>' > "$R/installers/extracted/revit2021/setup.xml"
    # the Mac hardware checks pass in the sandbox copy, so these runs work on any machine
    sed -i '' -e 's|sysctl -n hw.optional.arm64|echo 1|' -e 's|sysctl -n sysctl.proc_translated|echo 0|' \
      -e 's|/usr/bin/arch -x86_64 /usr/bin/true|true|' "$R/install.sh"
    printf '#!/bin/bash\nexit 0\n' > "$CXF/bin/cxbottle"; chmod +x "$CXF/bin/cxbottle"
    local t; for t in 7zz winetricks cabextract; do printf '#!/bin/bash\nexit 0\n' > "$T/bin/$t"; chmod +x "$T/bin/$t"; done
    echo '<Setup/>' > "$R/installers/extracted/revit2024/setup.xml"; touch "$R/installers/redist/win7sp1/x64/msls31.dll"
    local s; for s in get-shims get-redist unpack-revit make-apps; do printf '#!/bin/bash\necho "%s $*" >> "%s/calls"\n' "$s" "$T" > "$R/scripts/$s.sh"; done
    cat > "$R/scripts/new-bottle.sh" <<EOF
#!/bin/bash
echo "new-bottle \$*" >> "$T/calls"; mkdir -p "$BOTTLES/\$2/drive_c"; printf '[Bottle]\n"Description" = "Revit %s"\n' "\$1" > "$BOTTLES/\$2/cxbottle.conf"
EOF
    cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
echo "run-steps \$* RUN_DIR=\$RUN_DIR" >> "$T/calls"
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
echo dynamo >> "\$RUN_DIR/failed.txt"; touch "\$RUN_DIR/steps-ended"; exit 1
EOF
    chmod +x "$R"/scripts/*.sh
  }
  INST_ENV=(env "${CLEAN_ENV[@]}" HOME="$H" REVIT_CX="$CXF" PATH="$T/bin:$PATH")
  inst() { OUT="$(cd / && "${INST_ENV[@]}" /bin/bash "$R/install.sh" "$@" 2>&1)"; RC=$?; }
  # no Ghostscript anywhere on PATH (a Mac with Homebrew may have it): only the stubbed tools and the system
  prep; OUT="$(cd / && "${INST_ENV[@]}" PATH="$T/bin:/usr/bin:/bin" /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  if ! grep -q "gs not found" <<<"$OUT"; then ok "preflight does not ask for Ghostscript"; else fail "preflight does not ask for Ghostscript" "$OUT"; fi
  prep; inst 2024 rvt2024-t
  if [ "$RC" = 1 ] && grep -qF "Some steps failed" <<<"$OUT" && grep -qx "  dynamo" <<<"$OUT"; then ok "install.sh goes on after a failed fix and lists it"
  else fail "install.sh goes on after a failed fix and lists it" "rc=$RC
$OUT"; fi
  grep -qF "make-apps 2024 rvt2024-t" "$T/calls" && ok "install.sh reaches make-apps" || fail "install.sh reaches make-apps" "$(cat "$T/calls")"
  grep -qF "RUN_DIR=$R/logs/rvt2024-t/" "$T/calls" && ok "install.sh passes its run folder" || fail "install.sh passes its run folder" "$(cat "$T/calls")"
  prep; OUT="$(cd / && exec 7>"$T/ev" && "${INST_ENV[@]}" REVIT_EVENTS_FD=7 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  if grep -q '"event":"action","id":"shims","state":"running"' "$T/ev" && grep -q '"event":"action","id":"apps","state":"done","exit":0' "$T/ev"; then
    ok "install.sh emits each action"; else fail "install.sh emits each action" "$(cat "$T/ev")"; fi
  # the plan, before the first action: the actions as they ran and the profile's steps, both arrays of strings
  steps24="$(cd / && HOME="$H" ROOT="$R" /bin/bash -c '. "$ROOT/scripts/lib/common.sh"; load_profile 2024; echo "${STEPS[*]}"')"
  if /usr/bin/perl -MJSON::PP -e 'my ($plan, @ran, $n, $first); open(my $f, "<", $ARGV[0]) or exit 1;
    while (<$f>) { my $e = decode_json($_); if ($e->{event} eq "plan") { $n++; $plan = $e; $first //= "plan" }
      if ($e->{event} eq "action") { $first //= "action"; push @ran, $e->{id} if $e->{state} eq "running" } }
    exit 1 unless $n == 1 && $first eq "plan" && ref $plan->{actions} eq "ARRAY" && ref $plan->{steps} eq "ARRAY";
    exit 1 if grep { ref $_ } @{$plan->{actions}}, @{$plan->{steps}};
    exit 1 unless "@{$plan->{actions}}" eq "@ran" && "@{$plan->{steps}}" eq $ARGV[1]' "$T/ev" "$steps24"
  then ok "install.sh: one plan event first, its actions and steps"; else fail "install.sh: one plan event first, its actions and steps" "$(cat "$T/ev")"; fi
  prep; OUT="$(cd / && exec 7>"$T/ev" && "${INST_ENV[@]}" REVIT_EVENTS_FD=7 INSTALL_DRYRUN=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  ! grep -q '"event":"plan"' "$T/ev" && ok "a dry run sends no plan" || fail "a dry run sends no plan" "$(cat "$T/ev")"
  prep
  printf '#!/bin/bash\nexit 1\n' > "$R/scripts/get-redist.sh"
  OUT="$(cd / && exec 7>"$T/ev" && "${INST_ENV[@]}" REVIT_EVENTS_FD=7 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  if /usr/bin/perl -MJSON::PP -e 'my ($plan, @ran); open(my $f, "<", $ARGV[0]) or exit 1;
    while (<$f>) { my $e = decode_json($_); $plan = $e if $e->{event} eq "plan"; push @ran, $e->{id} if $e->{event} eq "action" && $e->{state} eq "running" }
    my @p = @{$plan->{actions}}; exit 1 unless @ran && @ran < @p; for my $i (0..$#ran) { exit 1 unless $ran[$i] eq $p[$i] }' "$T/ev"
  then ok "install.sh cut short: what ran is the start of the plan"; else fail "install.sh cut short: what ran is the start of the plan" "$(cat "$T/ev")"; fi
  prep; printf '#!/bin/bash\nexit 1\n' > "$R/scripts/get-shims.sh"; inst 2024 rvt2024-t
  if [ "$RC" = 1 ] && grep -qF "Step failed: scripts/get-shims.sh" <<<"$OUT"; then ok "a failed action stops install.sh"; else fail "a failed action stops install.sh" "$OUT"; fi
  grep -qE '^   shims +exit=1 ' "$R"/logs/rvt2024-t/*-install/summary.txt && ok "the failed action is in summary.txt" || fail "the failed action is in summary.txt" ""
  OUT="$(cd / && HOME="$H" ROOT="$R" /bin/bash -c '. "$ROOT/scripts/lib/common.sh"; lock_free && echo free')"
  [ "$OUT" = free ] && ok "the lock is free after install.sh" || fail "the lock is free after install.sh" "$OUT"
  grep -qF "Last log:" <<<"$(cd / && "${INST_ENV[@]}" /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)" \
    && ok "a failed action names its log" || fail "a failed action names its log" ""
  # the engine's text for the failure reaches the app: the failed action's log tail as an error event (fd 7 only)
  norm() { sed -e 's|logs/rvt2024-t/[^ )/]*|logs/RUN|g' <<<"$1"; }
  prep; printf '#!/bin/bash\necho "first line"\necho "why it failed"\nexit 1\n' > "$R/scripts/get-shims.sh"
  OUT="$(cd / && exec 7>"$T/ev" && "${INST_ENV[@]}" REVIT_EVENTS_FD=7 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; with7="$OUT"
  rm -rf "$R/logs"; inst 2024 rvt2024-t
  if /usr/bin/perl -MJSON::PP -e 'my $ok = 0; open(my $f, "<", $ARGV[0]) or exit 1;
    while (<$f>) { my $e = decode_json($_); $ok = 1 if $e->{event} eq "message" && $e->{level} eq "error" && $e->{text} =~ /^shims: / && $e->{text} =~ /why it failed/ } exit !$ok' "$T/ev"
  then ok "install: the failed action's tail is an error event"; else fail "install: the failed action's tail is an error event" "$(cat "$T/ev")"; fi
  [ "$(norm "$with7")" = "$(norm "$OUT")" ] && ok "install: the error event changes nothing on the terminal" \
    || fail "install: the error event changes nothing on the terminal" "$(diff <(norm "$with7") <(norm "$OUT"))"
  # a runner that stopped (or failed) without recording a failed step: install.sh stops, even with Revit.exe in place
  prep; cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
echo "Stopped." >&2; exit 1
EOF
  chmod +x "$R/scripts/run-steps.sh"; inst 2024 rvt2024-t
  if [ "$RC" = 1 ] && grep -qF "Step failed: scripts/run-steps.sh" <<<"$OUT" && [ "$(grep make-apps "$T/calls")" = "make-apps 2024 rvt2024-t --remove" ]; then
    ok "a runner that stopped without a failed step stops install.sh"
  else fail "a runner that stopped without a failed step stops install.sh" "rc=$RC
$OUT"; fi
  # a runner that recorded a failed fix and then was stopped (a signal to it alone) before its last step: no steps-ended,
  # so install.sh stops too, though Revit.exe is there and failed.txt names only a fix
  prep; cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
echo fonts >> "\$RUN_DIR/failed.txt"; echo "Stopped." >&2; exit 1
EOF
  chmod +x "$R/scripts/run-steps.sh"; inst 2027 rvt2027-t
  if [ "$RC" = 1 ] && grep -qF "Step failed: scripts/run-steps.sh" <<<"$OUT" && [ "$(grep make-apps "$T/calls")" = "make-apps 2027 rvt2027-t --remove" ] \
    && [ -e "$BOTTLES/rvt2027-t/revit-macos/not-ready" ]; then ok "a runner stopped after a failed fix stops install.sh"
  else fail "a runner stopped after a failed fix stops install.sh" "rc=$RC
$(cat "$T/calls")
$OUT"; fi
  # a mark that cannot be written: install.sh stops before the steps
  prep; cat > "$R/scripts/new-bottle.sh" <<EOF
#!/bin/bash
echo "new-bottle \$*" >> "$T/calls"; mkdir -p "$BOTTLES/\$2/drive_c"; printf '[Bottle]\n"Description" = "Revit %s"\n' "\$1" > "$BOTTLES/\$2/cxbottle.conf"
mkdir -p "$BOTTLES/\$2/revit-macos/not-ready"
EOF
  chmod +x "$R/scripts/new-bottle.sh"; inst 2027 rvt2027-t
  if [ "$RC" = 1 ] && ! grep -q "^run-steps" "$T/calls" && grep -qF "Cannot mark" <<<"$OUT"; then ok "a mark that cannot be written stops install.sh"
  else fail "a mark that cannot be written stops install.sh" "rc=$RC
$(cat "$T/calls")
$OUT"; fi
  # TERM (or Ctrl-C) during an action: install.sh passes TERM on, waits for the action to stop, then stops itself
  prep; cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
trap 'echo stopping >> "$T/calls"; sleep 1; echo stopped >> "$T/calls"; exit 1' TERM
echo "run-steps started" >> "$T/calls"; sleep 10 >/dev/null 2>&1 9>&- & wait \$!
echo "run-steps was not stopped" >> "$T/calls"
EOF
  chmod +x "$R/scripts/run-steps.sh"
  (cd / && exec "${INST_ENV[@]}" /bin/bash "$R/install.sh" 2024 rvt2024-t) > "$T/out" 2>&1 & ip=$!
  for i in $(seq 1 50); do grep -q "run-steps started" "$T/calls" 2>/dev/null && break; sleep 0.2; done
  kill -TERM "$ip"; wait "$ip"; RC=$?
  if [ "$RC" = 1 ] && grep -qx stopped "$T/calls" && grep -qF "Stopped." "$T/out" && [ "$(grep make-apps "$T/calls")" = "make-apps 2024 rvt2024-t --remove" ]; then
    ok "TERM: install.sh stops after the running action"
  else fail "TERM: install.sh stops after the running action" "rc=$RC
$(cat "$T/calls" "$T/out")"; fi
  # a critical step that failed (the runner leaves stopped): install.sh stops without apps, and removes the bottle's
  # launchers once (a rebuild keeps the name: the old ones would start the half-made bottle); the bottle stays not ready
  for yc in "2020 ncryptshim" "2020 rvtfix" "2020 wineriched" "2023 ncryptshim" "2023 rvtfix" "2023 wineriched" "2024 ncryptshim" "2024 rvtfix" "2024 wineriched" "2025 ncryptshim" "2025 rvtfix" "2025 wineriched" "2026 ncryptshim" "2026 rvtfix" "2026 wineriched" "2027 ncryptshim" "2027 rvtfix" "2027 wineriched" "2024 rvt"; do
    y="${yc% *}"; st="${yc#* }"; prep; cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
echo "run-steps \$*" >> "$T/calls"
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
echo $st >> "\$RUN_DIR/failed.txt"; touch "\$RUN_DIR/stopped"; exit 1
EOF
    chmod +x "$R/scripts/run-steps.sh"; inst "$y" "rvt$y-t"
    if [ "$RC" = 1 ] && [ "$(grep make-apps "$T/calls")" = "make-apps $y rvt$y-t --remove" ] && [ -e "$BOTTLES/rvt$y-t/revit-macos/not-ready" ] \
      && ! grep -qF "Some steps failed" <<<"$OUT"; then ok "$y: a failed $st stops install.sh, removes the launchers, not ready"
    else fail "$y: a failed $st stops install.sh, removes the launchers, not ready" "rc=$RC
$(cat "$T/calls")
$OUT"; fi
  done
  # the mark comes right after the bottle action, before the steps; an install that ends well takes it away
  prep; cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
[ -e "$BOTTLES/\$2/revit-macos/not-ready" ] && echo "not-ready during steps" >> "$T/calls"
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
EOF
  chmod +x "$R/scripts/run-steps.sh"; inst 2027 rvt2027-t
  if [ "$RC" = 0 ] && grep -qx "not-ready during steps" "$T/calls" && [ ! -e "$BOTTLES/rvt2027-t/revit-macos/not-ready" ] \
    && [ "$(grep make-apps "$T/calls")" = "make-apps 2027 rvt2027-t --remove
make-apps 2027 rvt2027-t" ]; then ok "not-ready from the bottle action until the install ends well; the old launchers go at the mark"
  else fail "not-ready from the bottle action until the install ends well; the old launchers go at the mark" "rc=$RC
$(cat "$T/calls")"; fi
  # TERM right after the bottle action (before the steps): one --remove, the mark stays
  prep; cat > "$R/scripts/new-bottle.sh" <<EOF
#!/bin/bash
mkdir -p "$BOTTLES/\$2/drive_c"; printf '[Bottle]\n"Description" = "Revit %s"\n' "\$1" > "$BOTTLES/\$2/cxbottle.conf"
echo "bottle made" >> "$T/calls"
EOF
  cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
echo "run-steps started" >> "$T/calls"; sleep 10 >/dev/null 2>&1 9>&- & wait \$!
EOF
  chmod +x "$R/scripts/new-bottle.sh" "$R/scripts/run-steps.sh"
  (cd / && exec "${INST_ENV[@]}" /bin/bash "$R/install.sh" 2027 rvt2027-t) > "$T/out" 2>&1 & ip=$!
  for i in $(seq 1 50); do grep -q "bottle made" "$T/calls" 2>/dev/null && break; sleep 0.1; done
  kill -TERM "$ip"; wait "$ip"; RC=$?
  if [ "$RC" = 1 ] && [ "$(grep -c -- "--remove" "$T/calls")" = 1 ] && [ -e "$BOTTLES/rvt2027-t/revit-macos/not-ready" ]; then
    ok "TERM after the bottle: one --remove, not ready"
  else fail "TERM after the bottle: one --remove, not ready" "rc=$RC
$(cat "$T/calls" "$T/out")"; fi
  # KILL after the bottle action: no exit handler runs; the launchers are already gone and the mark stays
  prep; cat > "$R/scripts/new-bottle.sh" <<EOF
#!/bin/bash
mkdir -p "$BOTTLES/\$2/drive_c"; printf '[Bottle]\n"Description" = "Revit %s"\n' "\$1" > "$BOTTLES/\$2/cxbottle.conf"
echo "bottle made" >> "$T/calls"
EOF
  cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
echo "run-steps started" >> "$T/calls"; sleep 10 >/dev/null 2>&1 9>&- & wait \$!
EOF
  chmod +x "$R/scripts/new-bottle.sh" "$R/scripts/run-steps.sh"
  (cd / && exec "${INST_ENV[@]}" /bin/bash "$R/install.sh" 2027 rvt2027-t) > "$T/out" 2>&1 & ip=$!
  for i in $(seq 1 50); do grep -q "run-steps started" "$T/calls" 2>/dev/null && break; sleep 0.1; done
  kill -KILL "$ip"; wait "$ip" 2>/dev/null
  if [ "$(grep -c -- "--remove" "$T/calls")" = 1 ] && [ -e "$BOTTLES/rvt2027-t/revit-macos/not-ready" ]; then
    ok "KILL after the bottle: the launchers were already removed, not ready"
  else fail "KILL after the bottle: the launchers were already removed, not ready" "$(cat "$T/calls" "$T/out")"; fi
  # 2020 and 2023-2027 need no msls31.dll; 2021 does
  prep; rm "$R/installers/redist/win7sp1/x64/msls31.dll"
  for y in 2020 2023 2024 2025 2026 2027; do inst "$y" "rvt$y-t"; ! grep -qF "msls31.dll missing" <<<"$OUT" && ok "$y installs without msls31.dll" || fail "$y installs without msls31.dll" "$OUT"; done
  inst 2021 rvt2021-t; [ "$RC" = 1 ] && grep -qF "msls31.dll missing" <<<"$OUT" && ! grep -q "^run-steps 2021" "$T/calls" && [ "$(grep -c "^ *✗ " <<<"$OUT")" = 1 ] && ok "2021 asks for msls31.dll" || fail "2021 asks for msls31.dll" "$OUT"
  # 2023, 2024 and 2026 with no SP1 cache at all end well: the runner ran, launchers made, the bottle ready; the RichEdit
  # download never
  for y in 2023 2024 2026; do
  prep; rm -rf "$R/installers/redist/win7sp1"
  printf '#!/bin/bash\necho "get-win7-richedit $*" >> "%s/calls"; exit 1\n' "$T" > "$R/scripts/get-win7-richedit.sh"
  cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
echo "run-steps \$*" >> "$T/calls"
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
EOF
  chmod +x "$R/scripts/run-steps.sh" "$R/scripts/get-win7-richedit.sh"; inst $y rvt$y-t
  if [ "$RC" = 0 ] && grep -q "^run-steps $y rvt$y-t" "$T/calls" && grep -qx "make-apps $y rvt$y-t" "$T/calls" \
    && ! grep -q get-win7-richedit "$T/calls" && [ ! -e "$BOTTLES/rvt$y-t/revit-macos/not-ready" ]; then ok "$y installs with no SP1 cache: apps made, ready"
  else fail "$y installs with no SP1 cache: apps made, ready" "rc=$RC
$(cat "$T/calls")
$OUT"; fi
  done
  prep; mkdir -p "$T/data/installers/extracted/revit2024" "$T/data/installers/redist/win7sp1/x64"
  echo '<Setup/>' > "$T/data/installers/extracted/revit2024/setup.xml"; touch "$T/data/installers/redist/win7sp1/x64/msls31.dll"
  rm -rf "$R/installers"; chmod -R a-w "$R"
  OUT="$(cd / && "${INST_ENV[@]}" REVIT_DATA="$T/data" /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?
  chmod -R u+w "$R"
  if [ "$RC" = 1 ] && grep -qF "Some steps failed" <<<"$OUT" && [ -d "$T/data/logs/rvt2024-t" ]; then ok "install.sh with DATA writes nothing into ROOT"
  else fail "install.sh with DATA writes nothing into ROOT" "rc=$RC
$OUT"; fi
  run_x() { /usr/bin/perl -MJSON::PP -ne '$x = decode_json($_)->{extracted}; END { print $x // "null" }' "$BOTTLES/$1/revit-macos/runs.ndjson"; }
  L="$(run_x rvt2024-t)"; [ "$L" = "$T/data/installers/extracted/revit2024" ] && ok "run record: an install with DATA names DATA's unpacked folder" \
    || fail "run record: an install with DATA names DATA's unpacked folder" "$L"
  # ---- source decisions ----
  srcprep() { prep; cp "$REPO/tools/installer_source.py" "$R/tools/"; mkdir -p "$R/installers/revit2024"
    printf 'A' > "$R/installers/revit2024/RVT_2024_NA_win_db_002_002.zip"; }
  srcrec() { # $1 = source_id to record in the unpacked folder ("" = the real one of the current files)
    ( cd "$R" && python3 -I tools/installer_source.py resolve 2024 installers/revit2024 installers/revit2024 /dev/null "$T/s.json" >/dev/null \
      && python3 -I tools/installer_source.py finalize "$T/s.json" "$T/h.tsv" >/dev/null )
    [ -z "$1" ] || /usr/bin/perl -MJSON::PP -0 -i -pe '$_ = do { my $s = decode_json($_); $s->{source_id} = "'"$1"'"; encode_json($s) }' "$T/s.json"
    cp "$T/s.json" "$R/installers/extracted/revit2024/.source"; }
  srcprep; srcrec ""; inst 2024 rvt2024-t
  if grep -qF "Some steps failed" <<<"$OUT" && ! grep -qF "unpacked from another installer" <<<"$OUT"; then ok "same source: the install goes on"
  else fail "same source: the install goes on" "$OUT"; fi
  srcprep; srcrec old; inst 2024 rvt2024-t
  if [ "$RC" = 1 ] && grep -qF "was unpacked from another installer" <<<"$OUT" && ! grep -q "new-bottle" "$T/calls"; then ok "another source stops the install"
  else fail "another source stops the install" "rc=$RC
$OUT"; fi
  srcprep; srcrec old; OUT="$(cd / && "${INST_ENV[@]}" REVIT_REUSE_EXTRACTED=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  grep -qF "Some steps failed" <<<"$OUT" && ok "--reuse-extracted goes on" || fail "--reuse-extracted goes on" "$OUT"
  check_src_kept() { [ -f "$R/installers/extracted/revit2024/.source" ] || return 1; grep -q '"source_id": *"old"' "$R/installers/extracted/revit2024/.source" 2>/dev/null || /usr/bin/perl -MJSON::PP -0 -ne 'exit(decode_json($_)->{source_id} eq "old" ? 0 : 1)' "$R/installers/extracted/revit2024/.source"; }
  check_src_kept && ok "--reuse-extracted keeps the old record" || fail "--reuse-extracted keeps the old record" ""
  srcprep; srcrec old; mkdir -p "$BOTTLES/rvt2024-b/drive_c/Program Files/Autodesk/Revit 2024"
  printf '[Bottle]\n"Description" = "Revit 2024"\n' > "$BOTTLES/rvt2024-b/cxbottle.conf"
  OUT="$(cd / && "${INST_ENV[@]}" REVIT_REEXTRACT=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?
  if [ "$RC" = 1 ] && grep -qF "bottle rvt2024-b still uses it" <<<"$OUT" && [ -f "$R/installers/extracted/revit2024/setup.xml" ]; then ok "--reextract refuses while another bottle uses it"
  else fail "--reextract refuses while another bottle uses it" "rc=$RC
$OUT"; fi
  OUT="$(cd / && "${INST_ENV[@]}" /bin/bash "$R/revit" check 2024 rvt2024-t --reextract --events "$T/evc" 2>&1)"; RC=$?
  if [ "$RC" = 1 ] && tail -1 "$T/evc/events.ndjson" | grep -qF '"result":"in_use"'; then ok "check --reextract with another bottle of the year ends in_use"
  else fail "check --reextract with another bottle of the year ends in_use" "rc=$RC
$OUT
$(cat "$T/evc/events.ndjson" 2>/dev/null)"; fi
  reext_from() { # $1 = DATA folder rvt2024-b was installed from: --reextract of the clone's unpacked folder
    srcprep; srcrec old; mkdir -p "$BOTTLES/rvt2024-b/drive_c/Program Files/Autodesk/Revit 2024"
    printf '[Bottle]\n"Description" = "Revit 2024"\n' > "$BOTTLES/rvt2024-b/cxbottle.conf"
    python3 -I -B "$R/tools/runlog.py" append "$BOTTLES/rvt2024-b" --kind install --year 2024 --run-id r --result ok \
      --requested rvt --extracted "$1/installers/extracted/revit2024"
    OUT="$(cd / && "${INST_ENV[@]}" REVIT_REEXTRACT=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?
  }
  mkdir -p "$T/app data/installers/extracted/revit2024"; reext_from "$T/app data"
  if ! grep -qF "still uses it" <<<"$OUT" && grep -qF "unpack-revit 2024" "$T/calls"; then ok "--reextract goes on while the other bottle was installed from another DATA folder"
  else fail "--reextract goes on while the other bottle was installed from another DATA folder" "rc=$RC
$OUT"; fi
  reext_from "$R"
  if [ "$RC" = 1 ] && grep -qF "bottle rvt2024-b still uses it" <<<"$OUT"; then ok "--reextract refuses while the other bottle was installed from this folder"
  else fail "--reextract refuses while the other bottle was installed from this folder" "rc=$RC
$OUT"; fi
  srcprep; srcrec old; mv "$R/installers/extracted/revit2024" "$R/installers/extracted/revit2024.old.77"
  sed -i '' 's|^echo "unpack-revit|echo "AGAIN=$REVIT_UNPACK_AGAIN unpack-revit|' "$R/scripts/unpack-revit.sh"
  ( cd / && "${INST_ENV[@]}" ROOT="$R" HOME="$H" /bin/bash -c '. "$ROOT/scripts/lib/common.sh"; lock_take test; REVIT_REEXTRACT=1 /bin/bash "$ROOT/install.sh" 2024 rvt2024-t' ) > "$T/out" 2>&1
  if [ -d "$R/installers/extracted/revit2024" ] && grep -qF "AGAIN=1 unpack-revit 2024" "$T/calls"; then ok "a cut-short swap is settled before the decision, and --reextract still unpacks again"
  else fail "a cut-short swap is settled before the decision" "$(cat "$T/out" "$T/calls")"; fi
  srcprep; rm -f "$R/installers/revit2024/"*; inst 2024 rvt2024-t
  grep -qF "Some steps failed" <<<"$OUT" && ok "unpacked files without installer files: used as before" || fail "unpacked without installer files" "$OUT"
  badci() { printf 'junk' > "$R/installers/revit2024/Create_Installer_RVT_2024_3_6_English_WIN64.exe"; }
  srcprep; badci; inst 2024 rvt2024-t
  grep -qF "Some steps failed" <<<"$OUT" && ok "a broken Create Installer, an unrecorded unpacked folder: used as before" || fail "broken CI, unrecorded unpacked" "$OUT"
  srcprep; srcrec ""; badci; OUT="$(cd / && "${INST_ENV[@]}" REVIT_REUSE_EXTRACTED=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  grep -qF "Some steps failed" <<<"$OUT" && ok "--reuse-extracted does not read a broken Create Installer" || fail "--reuse-extracted with a broken CI" "$OUT"
  srcprep; srcrec ""; badci; inst 2024 rvt2024-t
  if [ "$RC" = 1 ] && grep -qF "reuse-extracted" <<<"$OUT"; then ok "a broken Create Installer next to a recorded unpacked folder stops, with the way out"
  else fail "broken CI, recorded unpacked" "rc=$RC
$OUT"; fi
  prep; printf '#!/bin/bash\nmkdir -p "%s/rvt2024-t/drive_c/Program Files/Autodesk/Revit 2024"; touch "%s/rvt2024-t/drive_c/Program Files/Autodesk/Revit 2024/Revit.exe"\n' "$BOTTLES" "$BOTTLES" > "$R/scripts/run-steps.sh"
  inst 2024 rvt2024-t
  if [ "$RC" = 0 ] && ! grep -q "No such file" <<<"$OUT"; then ok "a clean install prints no file error"; else fail "a clean install prints no file error" "rc=$RC
$OUT"; fi
  # ---- run record: install.sh adds one line to the bottle it made ----
  runs() { echo "$BOTTLES/$1/revit-macos/runs.ndjson"; }
  last_run() { # $1 = bottle: "kind year result requested=a,b done=… skipped=… failed=… run_id=… lines=N"; nothing
    # unless every line is JSON
    /usr/bin/perl -MJSON::PP -ne 'my $x = eval { decode_json($_) }; ref $x eq "HASH" ? ($r = $x) : ($bad = 1); $n++;
      END { exit 3 if $bad || !$r; my $j = sub { join ",", @{$_[0]} };
        print join(" ", @$r{qw(kind year result)}, map("$_=" . $j->($r->{$_}), qw(requested done skipped failed)),
          "run_id=$r->{run_id}", "lines=$n"), "\n" }' "$(runs "$1")" 2>/dev/null
  }
  okrun() { # a runner that puts Revit.exe in place and writes two step lines, as run-steps.sh does
    cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
mkdir -p "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1"; touch "$BOTTLES/\$2/drive_c/Program Files/Autodesk/Revit \$1/Revit.exe"
printf '   %-10s exit=%-5s %s\n' vc 0 fine fonts skip "not needed" >> "\$RUN_DIR/summary.txt"
EOF
    chmod +x "$R/scripts/run-steps.sh"
  }
  oldbottle() { mkdir -p "$BOTTLES/rvt2024-t/drive_c/Program Files/Autodesk/Revit 2024"; printf '[Bottle]\n"Description" = "Revit 2024"\n' > "$BOTTLES/rvt2024-t/cxbottle.conf"; }
  S24="$(sed -n 's/^Steps: //p' "$REPO/tests/plans/2024.txt" | tr ' ' ',')"
  prep; okrun; inst 2024 rvt2024-t; L="$(last_run rvt2024-t)"
  if [ "$RC" = 0 ] && [ "$L" = "install 2024 ok requested=$S24 done=vc skipped=fonts failed= run_id=$(basename "$R"/logs/rvt2024-t/*-install) lines=1" ]; then
    ok "run record: install, ok, the year's steps from summary.txt (not the actions)"
  else fail "run record: install, ok" "rc=$RC $L
$OUT"; fi
  L="$(run_x rvt2024-t)"; [ "$L" = "$R/installers/extracted/revit2024" ] && ok "run record: an install names the clone's unpacked folder" \
    || fail "run record: an install names the clone's unpacked folder" "$L"
  prep; inst 2024 rvt2024-t; L="$(last_run rvt2024-t | cut -d' ' -f3,7)"
  [ "$L" = "partial failed=dynamo" ] && ok "run record: failed steps after Revit.exe: partial" || fail "run record: partial" "$L"
  prep; okrun; printf '#!/bin/bash\nexit 1\n' > "$R/scripts/make-apps.sh"; inst 2024 rvt2024-t; L="$(last_run rvt2024-t | cut -d' ' -f3,5)"
  if [ "$RC" = 1 ] && grep -qF "Step failed: scripts/make-apps.sh" <<<"$OUT" && [ "$L" = "failed done=vc" ]; then ok "run record: a failed action: failed"
  else fail "run record: a failed action: failed" "rc=$RC $L
$OUT"; fi
  prep; printf '#!/bin/bash\nexit 1\n' > "$R/scripts/get-shims.sh"; inst 2024 rvt2024-t
  [ "$RC" = 1 ] && [ ! -e "$BOTTLES/rvt2024-t" ] && ok "run record: none when the install stops before the bottle" || fail "run record: no bottle" "rc=$RC
$OUT"
  # a rebuild that stops before the bottle action: the bottle is still the old one, it gets no record
  prep; oldbottle; printf '#!/bin/bash\nexit 1\n' > "$R/scripts/get-shims.sh"
  OUT="$(cd / && "${INST_ENV[@]}" CX_RECREATE=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?
  [ "$RC" = 1 ] && [ ! -e "$(runs rvt2024-t)" ] && ok "run record: none in the old bottle of a rebuild that stops early" || fail "run record: old bottle" "rc=$RC
$OUT"
  # a rebuild whose bottle action fails before it deletes the old bottle (Revit was started meanwhile, cxbottle
  # --delete failed): the old bottle is untouched, it gets no record
  prep; oldbottle; printf '#!/bin/bash\necho "Revit 2024 is running" >&2; exit 1\n' > "$R/scripts/new-bottle.sh"
  OUT="$(cd / && "${INST_ENV[@]}" CX_RECREATE=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?
  if [ "$RC" = 1 ] && grep -qF "Step failed: scripts/new-bottle.sh" <<<"$OUT" && [ ! -e "$(runs rvt2024-t)" ]; then
    ok "run record: none in the old bottle when the rebuild's bottle action fails before replacing it"
  else fail "run record: failed bottle action, old bottle" "rc=$RC $(cat "$(runs rvt2024-t)" 2>/dev/null)
$OUT"; fi
  # a rebuild whose bottle action replaces the old bottle and then fails: the new bottle is this run's
  prep; oldbottle; cat > "$R/scripts/new-bottle.sh" <<EOF
#!/bin/bash
rm -rf "$BOTTLES/\$2"; mkdir -p "$BOTTLES/\$2/drive_c"
printf '[Bottle]\n"BottleID" = "b1"\n"Description" = "Revit %s"\n' "\$1" > "$BOTTLES/\$2/cxbottle.conf"; exit 1
EOF
  chmod +x "$R/scripts/new-bottle.sh"
  OUT="$(cd / && "${INST_ENV[@]}" CX_RECREATE=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?; L="$(last_run rvt2024-t | cut -d' ' -f1,3,9)"
  [ "$RC" = 1 ] && [ "$L" = "install failed lines=1" ] && ok "run record: a rebuild's new bottle gets the failed record" || fail "run record: new bottle of a failed rebuild" "rc=$RC $L
$OUT"
  # the bottle's identity is its cxbottle.conf and its BottleID: one rewritten in place with a new BottleID is new too
  prep; oldbottle; cat > "$R/scripts/new-bottle.sh" <<EOF
#!/bin/bash
printf '[Bottle]\n"BottleID" = "b2"\n' > "$BOTTLES/\$2/cxbottle.conf"; exit 1
EOF
  chmod +x "$R/scripts/new-bottle.sh"
  OUT="$(cd / && "${INST_ENV[@]}" CX_RECREATE=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"; RC=$?; L="$(last_run rvt2024-t | cut -d' ' -f1,3,9)"
  [ "$RC" = 1 ] && [ "$L" = "install failed lines=1" ] && ok "run record: a new BottleID is a new bottle" || fail "run record: new BottleID" "rc=$RC $L
$OUT"
  prep; cat > "$R/scripts/run-steps.sh" <<EOF
#!/bin/bash
trap 'exit 1' TERM
echo "run-steps started" >> "$T/calls"; sleep 10 >/dev/null 2>&1 9>&- & wait \$!
EOF
  chmod +x "$R/scripts/run-steps.sh"
  (cd / && exec "${INST_ENV[@]}" /bin/bash "$R/install.sh" 2024 rvt2024-t) > "$T/out" 2>&1 & ip=$!
  for i in $(seq 1 50); do grep -q "run-steps started" "$T/calls" 2>/dev/null && break; sleep 0.2; done
  kill -TERM "$ip"; wait "$ip"; RC=$?; L="$(last_run rvt2024-t | cut -d' ' -f3,9)"
  [ "$RC" = 1 ] && [ "$L" = "stopped lines=1" ] && ok "run record: TERM during an action: stopped" || fail "run record: TERM" "rc=$RC $L
$(cat "$T/out")"
  prep; oldbottle; OUT="$(cd / && "${INST_ENV[@]}" /bin/bash "$R/revit" check 2024 rvt2024-t 2>&1)"
  OUT="$OUT$(cd / && "${INST_ENV[@]}" INSTALL_DRYRUN=1 CX_RECREATE=1 /bin/bash "$R/install.sh" 2024 rvt2024-t 2>&1)"
  grep -qF "(dry run: nothing changed)" <<<"$OUT" && [ ! -e "$(runs rvt2024-t)" ] && ok "run record: none from ./revit check or a dry run" \
    || fail "run record: check" "$OUT"
  prep; okrun; OUT="$(cd / && "${INST_ENV[@]}" /bin/bash "$R/revit" install 2024 rvt2024-t 2>&1)"; RC=$?; L="$(last_run rvt2024-t | cut -d' ' -f3,8,9)"
  if [ "$RC" = 0 ] && [ "$L" = "ok run_id=$(ls "$R/logs/runs") lines=1" ] && ! grep -q "run record" <<<"$OUT"; then ok "run record: ./revit install: its run id, nothing printed"
  else fail "run record: ./revit install" "rc=$RC $L
$OUT"; fi

echo; echo "$((n - fails))/$n passed"; [ "$fails" -eq 0 ]
