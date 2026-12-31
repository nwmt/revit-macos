#!/usr/bin/env bash
# Tests of the git hooks, run in throwaway repositories: a quick check that they work here, and
# every test_<area> function in tests/hooks.d/*.sh, which belongs to the project.
# Usage: tests/hooks.sh [area ...]
# Without arguments every area runs in its own process, HOOK_TEST_JOBS at a time.
set -u
# A check that wrongly reads stdin must fail here, not wait for a terminal.
exec </dev/null
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
SELF="$ROOT/tests/hooks.sh"
TMP_ROOT="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP_ROOT"' EXIT

# Kept apart: the tests must run without CI, yet know whether a skip would pass unseen there.
export HOOKS_CI="${HOOKS_CI-${CI:-}}"
# A hook that runs these tests exports GIT_DIR, which would aim sandbox commands at the real repository.
unset $(git rev-parse --local-env-vars) GIT_EDITOR CI
# Isolate from the developer's own git config and hooks.
export GIT_CONFIG_GLOBAL="$TMP_ROOT/gitconfig"
# A detached maintenance run packs loose objects while a test copies or deletes them.
printf '[maintenance]\n\tauto = false\n[gc]\n\tauto = 0\n' > "$GIT_CONFIG_GLOBAL"
export GIT_CONFIG_NOSYSTEM=1

# A part may put stand-ins in front of PATH, and the areas started by run_all inherit it.
export SYSTEM_PATH="${SYSTEM_PATH-$PATH}"

# Non-English text built from bytes, so this file itself stays English-only.
CYR="$(printf "\321\202\320\265\321\201\321\202")"
NL='
'
PASS=0
FAIL=0
OUT="$TMP_ROOT/out"

# A file, because preparation also fails inside $(...) and pipelines, where FAIL is lost.
SETUP_FAILS="$TMP_ROOT/setup-fails"
: > "$SETUP_FAILS"
setup_failed() { echo "FAIL (setup): $*" >&2; echo x >> "$SETUP_FAILS"; return 1; }

passed() { PASS=$((PASS + 1)); }
failed() { FAIL=$((FAIL + 1)); echo "FAIL $1"; head -20 "$OUT" | sed 's/^/    /'; }

expect_ok() {
  local label=$1; shift
  if "$@" > "$OUT" 2>&1; then passed; else failed "(expected success): $label"; fi
}

expect_fail() {
  local label=$1 rc; shift
  "$@" > "$OUT" 2>&1 && rc=0 || rc=$?
  case $rc in
    0) failed "(expected failure): $label" ;;
    126|127) failed "(the command cannot run): $label" ;;
    *) passed ;;
  esac
}

# For checks where any other code means "the check broke".
expect_rc() {
  local want=$1 label=$2 rc; shift 2
  "$@" > "$OUT" 2>&1; rc=$?
  if [ "$rc" = "$want" ]; then passed; else failed "(expected exit $want, got $rc): $label"; fi
}

expect_output() {
  if grep -Eq -- "$2" "$OUT"; then passed; else failed "(output did not match /$2/): $1"; fi
}

expect_exactly() {
  if [ "$(cat "$OUT")" = "$2" ]; then passed; else failed "(output was not exactly '$2'): $1"; fi
}

expect_no_output() {
  local rc
  grep -Eq -- "$2" "$OUT"; rc=$?
  if [ $rc = 1 ]; then passed; else failed "(output matched /$2/, or grep broke): $1"; fi
}

# The space and Cyrillic letters in the path are deliberate: hooks must quote paths.
new_sandbox() {
  local d
  if d="$(mktemp -d "$TMP_ROOT/sand box ${CYR}.XXXXXX")" && fill_sandbox "$d" "${1:-}"; then
    printf '%s\n' "$d"
  else
    setup_failed "new_sandbox"
    # A path nothing can enter or create: an empty one would make cd stay where it is.
    printf '%s\n' /dev/null/no-sandbox
    return 1
  fi
}

fill_sandbox() {
  local d=$1 s
  git -C "$d" init -q -b main || return 1
  mkdir -p "$d/.githooks" || return 1
  if [ -d "$ROOT/.githooks" ]; then cp -R "$ROOT/.githooks/." "$d/.githooks/" || return 1; fi
  printf '%s\n' "$2" > "$d/.githooks/policy.sh" || return 1
  for s in setup verify link-skills; do
    [ -f "$ROOT/scripts/$s" ] || continue
    mkdir -p "$d/scripts" && cp "$ROOT/scripts/$s" "$d/scripts/" || return 1
  done
  git -C "$d" config user.name Test &&
  git -C "$d" config user.email test@example.com &&
  git -C "$d" add -A &&
  git -C "$d" commit -q -m "chore: init" &&
  git -C "$d" config core.hooksPath .githooks
}

in_repo() { local d=$1; shift; (cd "$d" || exit 1; "$@"); }

msg_check() {
  printf '%s\n' "$2" > "$1/.git/TEST_MSG" || setup_failed "msg_check"
  in_repo "$1" .githooks/commit-msg .git/TEST_MSG
}

# For preparation only: a failure counts against the run.
quiet_git() { git -c core.hooksPath=/dev/null "$@" || setup_failed "git $*"; }
check_index() { in_repo "$1" .githooks/check-tree --index; }
reset_sandbox() {
  in_repo "$1" quiet_git reset -q --hard
  in_repo "$1" git clean -qfd || setup_failed "git clean"
}
put_file() {
  { mkdir -p "$(dirname "$1/$2")" && printf '%b' "$3" > "$1/$2" && in_repo "$1" git add -- "$2"; } \
    || setup_failed "put_file $2"
}
put_bytes() {
  { mkdir -p "$(dirname "$1/$2")" && cat > "$1/$2" && in_repo "$1" git add -- "$2"; } \
    || setup_failed "put_bytes $2"
}

index_case() { # runs on the sandbox in $SB
  local want=$1 label=$2; shift 2
  reset_sandbox "$SB"
  "$@"
  if [ "$want" = ok ]; then expect_ok "$label" check_index "$SB"; else expect_fail "$label" check_index "$SB"; fi
}

new_remote() {
  local r
  { r="$(mktemp -d "$TMP_ROOT/remote.XXXXXX")" && git init -q --bare "$r" &&
    in_repo "$1" git remote add origin "$r"; } || setup_failed "new_remote"
}
commit_all() { put_file "$1" "$2" "$3"; in_repo "$1" quiet_git commit -q -m "${4:-test: add}"; }
head_of() { in_repo "$1" git rev-parse "${2:-HEAD}"; }
refused() {
  local rule=$1 path=$2; shift 2
  index_case fail "$@"
  expect_output "$1: $rule" "^check-tree: $rule: $path(:[0-9]+)?\$"
}

# A refusal counts only if it names its reason.
refuses() {
  local pattern=$1 label=$2; shift 2
  expect_fail "$label" "$@"
  expect_output "$label: reason" "$pattern"
}

test_smoke() {
  local SB at=@ secret
  local PATH=$SYSTEM_PATH
  SB="$(new_sandbox)"
  index_case ok "plain text" put_file "$SB" "docs/a b.md" "text\n"
  refused personal-data 'a\.md' "an address" put_file "$SB" a.md "ask someone${at}company.org\n"
  refused english-only 'a\.md' "text that is not English" put_file "$SB" a.md "$CYR\n"
  refused forbidden-extension 'a\.zip' "an archive" put_file "$SB" a.zip "x"
  refused forbidden-path '\.env' "an .env file" put_file "$SB" .env "A=1\n"
  reset_sandbox "$SB"
  expect_ok "a good message" msg_check "$SB" "feat(app): add x"
  refuses 'subject must be' "a message without a type" msg_check "$SB" "add x"
  refuses 'Co-Authored-By' "an AI co-author" msg_check "$SB" "feat: add x

Co-Authored-By: Claude <noreply@anthropic.com>"

  if ! command -v gitleaks >/dev/null 2>&1; then
    [ -z "$HOOKS_CI" ] || setup_failed "gitleaks is not installed"
    echo "SKIP pushes and secrets: gitleaks not found"
    return 0
  fi
  new_remote "$SB"
  expect_ok "first push" in_repo "$SB" git push -q origin main
  commit_all "$SB" .githooks/x "x\n"
  refuses 'only through a pull request' "the hooks straight to main" in_repo "$SB" git push -q origin main
  expect_ok "and on a branch" in_repo "$SB" git push -q origin main:refs/heads/fix/x
  secret="ghp_$(LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 36)"
  put_file "$SB" a.txt "token = \"$secret\"\n"
  refuses 'leaks found' "a secret in a commit" in_repo "$SB" git commit -q -m "feat: add a"
  reset_sandbox "$SB"
  refuses 'the secret gitleaks found' "a secret in a message" msg_check "$SB" "feat: add $secret"
}

engine_list() { # <list>
  local want path skills= n=0
  for path in scripts/link-skills .githooks/post-checkout .githooks/post-merge .githooks/post-rewrite; do
    [ ! -e "$ROOT/$path" ] || skills=1
  done
  while read -r want path || [ -n "$want" ]; do
    [[ $want =~ ^[0-9a-f]{40}$ && -n "$path" ]] || { failed "$1 has a broken line: $want $path"; continue; }
    n=$((n + 1))
    # A project without the skills module does not have these.
    case "$path" in scripts/link-skills|.githooks/post-*) [ -n "$skills" ] || continue ;; esac
    expect_ok "$path is as released; edit it where the engine comes from, not here" \
      test "$(git hash-object --no-filters "$ROOT/$path")" = "$want"
  done < "$ROOT/$1"
  expect_ok "$1 is there and not empty" test "$n" -gt 0
}

test_engine_files() {
  engine_list .githooks/engine-files
  # A public project may have client settings too, but only as an ignored file.
  if [ -d "$ROOT/.githooks/agent" ] ||
    git -C "$ROOT" ls-files --error-unmatch .claude/settings.json >/dev/null 2>&1; then
    engine_list .githooks/agent/engine-files
  fi
}

summary() {
  local n
  n=$(wc -l < "$SETUP_FAILS")
  FAIL=$((FAIL + n))
  echo "tests: $PASS passed, $FAIL failed"
  [ "$FAIL" -eq 0 ]
}

run_all() {
  local areas a p f line dir="$TMP_ROOT/areas"
  mkdir -p "$dir" || exit 1
  areas="$(declare -F | sed -n 's/^declare -f test_//p')"
  printf '%s\n' $areas | xargs -n 1 -P "${HOOK_TEST_JOBS:-4}" \
    sh -c '"$0" "$1" "$3" > "$2/$3.out" 2>&1; echo $? > "$2/$3.rc"' "$BASH" "$SELF" "$dir" \
    || setup_failed "xargs"
  for a in $areas; do
    cat "$dir/$a.out"
    line="$(tail -n 1 "$dir/$a.out")"
    if [[ $line =~ ^tests:\ ([0-9]+)\ passed,\ ([0-9]+)\ failed$ ]]; then
      p=${BASH_REMATCH[1]} f=${BASH_REMATCH[2]}
      PASS=$((PASS + p)); FAIL=$((FAIL + f))
      [ "$f" != 0 ] || [ "$(cat "$dir/$a.rc")" = 0 ] || setup_failed "area $a exited with an error"
    else
      setup_failed "area $a did not finish"
    fi
  done
}

main() {
  local a
  # Outside any repository, so no local git config or denylist reaches the checks.
  cd "$TMP_ROOT" || exit 1
  if [ $# = 0 ]; then run_all; else
    for a in "$@"; do
      if declare -F "test_$a" >/dev/null; then "test_$a"; else setup_failed "no test area: $a"; fi
    done
  fi
  summary
}

# Prefixed names, because the files of the project run in this same shell.
for _part in "$ROOT"/tests/hooks.d/*.sh; do
  [ -f "$_part" ] || continue
  _names=($(declare -F | sed 's/^declare -f //'))
  _before="$(declare -f "${_names[@]}")"
  . "$_part" || setup_failed "source $_part"
  if [ "$(declare -f "${_names[@]}")" != "$_before" ]; then
    for _name in "${_names[@]}"; do
      _now="$(declare -f "$_name")"
      case "$NL$_before$NL" in *"$NL${_now:-?}$NL"*) ;; *) echo "${_part#"$ROOT/"} redefines $_name" >&2 ;; esac
    done
    echo "  fix: give the functions of a project names of their own, such as test_app_<name>" >&2
    exit 1
  fi
done

main "$@"
