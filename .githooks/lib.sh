# Shared rules for the git hooks. Sourced, not executed; the caller sets HOOKS to this folder.

TYPES='feat|fix|perf|refactor|style|docs|chore|test|ci|build'
KEBAB='[a-z0-9]+(-[a-z0-9]+)*'
POLICY_KEYS="LANG_EXEMPT LANG_EXEMPT_BODY FORBID_PATHS FORBID_EXT ALLOW_PATHS ALLOW_BINARY LARGE_FILES \
MAX_FILE_KB MAX_IMAGE_KB MAIN_GUARD_PATHS CONFIRM_PATHS PREPUSH_VERIFY"
RC=0

branch_ok() {
  case "$1" in main|dependabot/?*) return 0 ;; esac
  printf '%s\n' "$1" | grep -Eq "^($TYPES)(/$KEBAB)+$"
}

branch_help() {
  echo "Branch names must be \"main\" or \"type/kebab-case-description\"." >&2
  echo "Allowed types: ${TYPES//|/, }" >&2
}

fix_hint() {
  case "$1" in
    policy) echo 'make .githooks/policy.sh load with status 0 and no exit; try bash -n on it' ;;
    scanner) echo 'the check itself broke; make sure perl and git work, then retry' ;;
    english-only) echo 'write it in English, or add the path to LANG_EXEMPT in .githooks/policy.sh' ;;
    personal-data) echo 'replace it with a placeholder such as <name> or test@example.com' ;;
    forbidden-path) echo 'unstage it; except for .env files, ALLOW_PATHS in .githooks/policy.sh can permit a path' ;;
    forbidden-extension) echo 'unstage it; except for key files, ALLOW_PATHS in .githooks/policy.sh can permit a path' ;;
    env-example) echo 'leave each value empty or write <placeholder>' ;;
    symlink) echo 'commit a regular file instead' ;;
    submodule) echo 'remove the submodule and vendor the files or add a package dependency' ;;
    too-large) echo 'shrink it, or use LARGE_FILES or MAX_FILE_KB in .githooks/policy.sh' ;;
    image-too-large) echo 'compress the image, or raise MAX_IMAGE_KB in .githooks/policy.sh' ;;
    image-signature) echo 'export the image again so its content matches the extension' ;;
    binary) echo 'unstage it, or add the path to ALLOW_BINARY in .githooks/policy.sh' ;;
    lfs-pointer) echo 'commit the real file; Git LFS is not used here' ;;
    bash-syntax) echo 'run bash -n on the file and fix the error' ;;
    bash-name-utf8) echo 'write ${name} instead of $name before a non-ASCII character' ;;
    conflict-marker) echo 'resolve the conflict, then remove the markers and any .rej file' ;;
    *) echo 'see policy_check_file in .githooks/policy.sh' ;;
  esac
}

# Never pass matched text: hook output ends up in CI logs.
report() {
  if [ -n "${3:-}" ]; then echo "check-tree: $1: $2:$3" >&2; else echo "check-tree: $1: $2" >&2; fi
  echo "  fix: ${4:-$(fix_hint "$1")}" >&2
  RC=1
}

# The globs are a newline list, and "*" crosses "/".
matches_any() {
  local rest="$2
" pat
  while [ -n "$rest" ]; do
    pat="${rest%%
*}"
    rest="${rest#*
}"
    [ -n "$pat" ] || continue
    case "$1" in $pat) return 0 ;; esac
  done
  return 1
}

# Bans ignore case, because macOS and Windows file systems usually do; allowances do not.
banned() {
  local rc
  shopt -s nocasematch
  matches_any "$1" "$2"
  rc=$?
  shopt -u nocasematch
  return $rc
}

load_policy() {
  local out line key value ok= tab='	' nl='
'
  unset $POLICY_KEYS HAS_CHECK
  for key in $POLICY_KEYS; do eval "$key="; done
  if out="$("$HOOKS/policy-read" "$HOOKS/policy.sh")"; then
    while IFS= read -r line; do
      if [ "$line" = "END${tab}ok" ]; then ok=1; break; fi
      case "$line" in *"$tab"*) ;; *) break ;; esac
      key="${line%%"$tab"*}"
      value="${line#*"$tab"}"
      case "$key" in ''|*[!A-Z_]*) break ;; esac
      case " $POLICY_KEYS HAS_CHECK " in *" $key "*) ;; *) break ;; esac
      eval "$key=\${$key:+\$$key\$nl}\$value"
    done <<END_OF_POLICY
$out
END_OF_POLICY
  fi
  : "${MAX_FILE_KB:=1024}" "${MAX_IMAGE_KB:=500}" "${PREPUSH_VERIFY:=1}"
  # A size that is not a number would make every later comparison false.
  case "$MAX_FILE_KB$MAX_IMAGE_KB" in *[!0-9]*) ok= ;; esac
  [ -n "$ok" ] || { report policy .githooks/policy.sh; exit 1; }
}

# Both scanners return 0 (found), 1 (clean) or 2 (broken). Perl reports 10 or 11, so that
# a perl that fails or dies cannot pass for either answer.
scan_status() {
  case $1 in 10) return 0 ;; 11) return 1 ;; *) return 2 ;; esac
}

# English only: letters must be A-Z/a-z; digits, punctuation and symbols are fine.
# A line that is not UTF-8 counts as found: its letters cannot be checked.
# NFC first, so "e" + combining accent counts as one non-English letter.
has_foreign_letters() {
  perl -MEncode -MUnicode::Normalize -ne '
    BEGIN { binmode STDIN; binmode STDOUT }
    my $bytes = $_;
    my $text = eval { Encode::decode("UTF-8", $bytes, Encode::FB_CROAK) };
    if (!defined $text || NFC($text) =~ /(?![A-Za-z])\p{L}|\p{L}\p{M}/) { $f = 1; print if $ENV{SHOW} }
    END { $? = $? ? 2 : $f ? 10 : 11 }'
  scan_status $?
}

# Personal values come from this machine, never from a file in the repo,
# so the denylist itself cannot leak. Extra words: one per line in .git/info/denylist,
# printed after a tab, because find_personal treats them differently. "*word*" marks a short one
# to be found inside longer words.
personal_patterns() {
  case "${HOME:-}" in ''|/|/root) ;; *) printf '%s\n' "$HOME" ;; esac
  { hostname -s 2>/dev/null || hostname 2>/dev/null; } | head -1 \
    | grep -Eiv -e '^(mac|macbook|macbook-air|macbook-pro|imac|mac-mini|mac-studio|mac-pro|localhost)$' \
      -e '^(ubuntu|debian|fedora|centos|raspberrypi|dev|test|web|app|db|server|host|build|runner|desktop|laptop)$'
  local email
  email="$(git config user.email 2>/dev/null)"
  [ $? -le 1 ] || return 2
  printf '%s\n' "$email" | grep -Eiv "noreply|@example\.(com|org|net)$"
  local common deny words tab='	'
  # The common dir, because linked worktrees share one info folder.
  common="$(git rev-parse --git-common-dir 2>/dev/null)" || return 2
  deny="$common/info/denylist"
  [ -e "$deny" ] || return 0
  # BSD grep exits 1 on a folder, the same as "no lines".
  [ -f "$deny" ] && [ -r "$deny" ] || return 2
  # NUL bytes (UTF-16, say) would leave words that match nothing.
  tr -d '\000' < "$deny" | cmp -s - "$deny" || return 2
  words="$(tr -d '\r' < "$deny")" || return 2
  printf '%s\n' "$words" | LC_ALL=C sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' -e "s/^/$tab/" || return 2
}

# stdin: lines, ideally "path:line:text". Prints only "path:line", or "line N" when there is
# no such prefix or the prefix is itself personal. Generic: emails except noreply/example, home paths of a real user on
# macOS and Windows. Specific: personal_patterns.
# --binary: compressed bytes often look like a short address or word, so those are ignored.
find_personal() {
  local patterns binary=
  [ "${1:-}" != --binary ] || binary=1
  patterns="$(personal_patterns)" || return 2
  PERSONAL="$patterns" BINARY="$binary" perl -ne '
    BEGIN {
      binmode STDIN; binmode STDOUT;
      for (split /\n/, $ENV{PERSONAL}) {
        my $denied = s/^\t//;
        # A star asks for a short word to be found inside longer words too.
        my $inside = $denied && s/^\s*\*+//;
        $inside ||= $denied && /\*\s*$/;
        s/\*+\s*$// if $inside;
        my $long = (() = /[^\x80-\xBF]/g) >= 5;
        next if !length || $ENV{BINARY} && !$long;
        # A short word or a host name would flag ordinary longer words, so those must stand alone.
        push @p, $inside || $denied && $long ? qr/\Q$_\E/i : qr/(?<![A-Za-z0-9])\Q$_\E(?![A-Za-z0-9])/i;
      }
    }
    sub personal {
    local $_ = shift;
    my $hit = 0;
    my $bot = /^Signed-off-by: dependabot\[bot\]/;
    while (/([A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,})/g) {
      my ($e, $end) = ($1, $+[0]);
      my $word_ends = substr($_, $end, 1) !~ /\w/;
      next if $bot && $e eq "support\@github.com";
      next if $ENV{BINARY} && $e !~ /^[^@]{3,}\@[^.]{3,}\./;
      # An ssh login, a retina asset and a package version have the shape of an address.
      next if $e =~ /^git\@/;
      next if $word_ends && $e =~ /\@[23]x\.(?i:png|jpe?g|gif|webp|svg|avif|heic)$/;
      next if $e =~ /\@\d+\.\d+\.\d+[.-]/;
      $hit = 1 unless $e =~ /noreply|[\@.]example\.(?:com|org|net)$/i;
    }
    # A space or comma can be part of a user name, so an exempt name must visibly end there.
    my $rest = qr/(?=[\\\/"\x27\x60)\]}>]|[.,;:!?](?:\s|$)|\r?$)/;
    my $name = qr/[^\s\/\\<>:"\x27\x60()\[\]{}|*?]+/;
    $hit = 1 if m{/Users/(?!<|\$|Shared$rest)$name};
    $hit = 1 if m{(?:\b[A-Za-z]:\\{1,2}|(?<![A-Za-z0-9_.-])/[A-Za-z]/)Users[\\/]{1,2}(?!<|\$|(?:Public|Default|All Users|Alice|crossover)$rest)$name}i;
    # The macOS rule exempts Shared, so a Windows path with forward slashes needs its own match.
    $hit = 1 if m{(?:\b[A-Za-z]:|(?<![A-Za-z0-9_.-])/[A-Za-z])/{1,2}Users/{1,2}Shared}i;
    for my $p (@p) { $hit = 1 if $_ =~ $p }
    return $hit;
    }
    if (personal($_)) {
      $f = 1;
      my ($at) = /^([^:]*:[0-9]+):/;
      print defined $at && !personal($at) ? "$at\n" : "line $.\n";
    }
    END { $? = $? ? 2 : $f ? 10 : 11 }'
  scan_status $?
}

AI='claude|anthropic|codex|openai|copilot|gemini|chatgpt|cursor|devin|gpt-[0-9]'
# What may stand before a signature on its line: symbols, :emoji:, an HTML tag, a "Label:" or a list number.
SIGNATURE_LEAD='[^A-Za-z0-9]*((:[a-z0-9_+-]+:|<[^>]*>|[a-z]+:|[0-9]+[.)])[^A-Za-z0-9]*)*'

refuse_message() { echo "Invalid commit message: $1" >&2; return 1; }

# grep's 1 is the only clean answer. The C locale keeps GNU grep from hiding lines as "binary".
text_has() { # <text> <regex> [grep option]; 0 found, 1 not found, 2 broken
  printf '%s\n' "$1" 2>/dev/null | LC_ALL=C grep -E ${3:-} -- "$2" >/dev/null
  case $? in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
}

message_lacks() { # <text> <regex> <reason>
  text_has "$1" "$2" -i
  case $? in
    1) return 0 ;;
    0) refuse_message "$3" ;;
    *) refuse_message "$(fix_hint scanner)" ;;
  esac
}

# "strip": git will drop the comment lines. A published message has none left to drop.
# Leaves the checked text in MESSAGE.
check_text() { # <file> [strip]
  local raw scanned
  raw="$(cat "$1")" || { refuse_message "cannot read it"; return 1; }
  MESSAGE=$raw scanned=$raw
  if [ "${2:-}" = strip ]; then
    MESSAGE="$(printf '%s\n' "$raw" | LC_ALL=C sed '/^#/d')" || { refuse_message "$(fix_hint scanner)"; return 1; }
    # Git itself names another commit's author and committer in the template it opens. A --cleanup
    # flag is invisible here, so only its promise to drop these lines counts.
    text_has "$raw" "^# with '#' will be ignored"
    case $? in
      0) scanned="$(printf '%s\n' "$raw" | LC_ALL=C sed -E '/^# (Author:    |Committer: )[^<> ][^<>]* <[^<>]*>$/d')" \
           || { refuse_message "$(fix_hint scanner)"; return 1; } ;;
      1) ;;
      *) refuse_message "$(fix_hint scanner)"; return 1 ;;
    esac
  fi
  printf '%s\n' "$MESSAGE" | SHOW= has_foreign_letters
  case $? in
    1) ;;
    0) refuse_message "write it in English (letters A-Z only)."; return 1 ;;
    *) refuse_message "$(fix_hint scanner)"; return 1 ;;
  esac
  message_lacks "$MESSAGE" "^[[:space:]]*co-authored-by:.*($AI|noreply@anthropic\.com)" \
    "remove the AI assistant Co-Authored-By trailer." || return 1
  message_lacks "$MESSAGE" "^$SIGNATURE_LEAD(generated|written|created) (with|by).*($AI)" \
    'remove the "Generated with ..." line.' || return 1
  printf '%s\n' "$scanned" | find_personal >/dev/null
  case $? in
    1) ;;
    0) refuse_message "remove personal data (email, home path, host name)."; return 1 ;;
    *) refuse_message "$(fix_hint scanner)"; return 1 ;;
  esac
}

check_message() { # <file> [strip]
  local subject
  check_text "$@" || return 1
  subject="$(printf '%s\n' "$MESSAGE" 2>/dev/null \
    | LC_ALL=C sed -n '/[^[:space:]]/{s/^[[:space:]]*//;s/[[:space:]]*$//;p;q;}')"
  text_has "$subject" '^(Merge |Revert "|Reapply "|fixup! |squash! |amend! )'
  case $? in 0) return 0 ;; 1) ;; *) refuse_message "$(fix_hint scanner)"; return 1 ;; esac
  text_has "$subject" "^($TYPES)(\($KEBAB\))?!?: .*[^[:space:]]$"
  case $? in
    0) ;;
    1) refuse_message 'subject must be "type(scope): description" or "type: description".' ;;
    *) refuse_message "$(fix_hint scanner)" ;;
  esac
}

# gitleaks exits 0 when its own git call fails, and only logs that. A mere git warning also
# makes it stop reading patches early.
run_gitleaks() { # <gitleaks args...>
  local out rc diag
  out="$(gitleaks "$@" --redact=100 --no-banner --no-color --log-level=warn 2>&1)"
  rc=$?
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  diag="$(printf '%s\n' "$out" | LC_ALL=C grep -E '(^| )(ERR|FTL|PNC)( |$)')"
  case $? in 1) return $rc ;; esac
  if text_has "$diag" ' ERR \[git\] (warning|hint):'; then
    echo "secret scan stopped: git printed a warning, and gitleaks stops reading at the first one." \
      "Fix what the [git] line above names, then retry." >&2
  else
    echo "secret scan failed: see the gitleaks output above." >&2
  fi
  return 1
}

# gitleaks takes an empty or reshaped patch as clean, so no git setting or attribute may shape it.
PATCH_ARGS='--text --no-textconv --no-color --no-ext-diff --root --diff-merges=separate --pretty=medium
  --date=default --encoding=UTF-8 --no-decorate --no-notes --no-abbrev-commit --no-show-signature
  --no-relative --inter-hunk-context=0 --src-prefix=a/ --dst-prefix=b/ -O/dev/null'

scan_patches() ( # <git log revisions...>
  n=${GIT_CONFIG_COUNT:-0}
  case $n in *[!0-9]*) echo "scan: GIT_CONFIG_COUNT is not a number" >&2; exit 1 ;; esac
  n=$((10#$n))
  for kv in color.ui=false color.diff=false log.showRoot=true diff.orderFile=/dev/null \
    diff.noprefix=false diff.mnemonicPrefix=false; do
    export "GIT_CONFIG_KEY_$n=${kv%%=*}" "GIT_CONFIG_VALUE_$n=${kv#*=}"
    n=$((n + 1))
  done
  export GIT_CONFIG_COUNT=$n
  run_gitleaks git --log-opts="$(echo $PATCH_ARGS) $*"
)

# "gitleaks git --staged" takes no diff options, so the index is scanned as a throwaway commit.
scan_staged() {
  local tree commit parent=
  tree="$(git write-tree)" || return 1
  ! git rev-parse -q --verify HEAD >/dev/null || parent=HEAD
  commit="$(GIT_AUTHOR_NAME=scan GIT_AUTHOR_EMAIL=scan@example.com GIT_COMMITTER_NAME=scan \
    GIT_COMMITTER_EMAIL=scan@example.com git commit-tree ${parent:+-p $parent} -m staged "$tree")" || return 1
  scan_patches -1 "$commit"
}

# core.hooksPath shadows the previously configured hooks; scripts/setup saves that path.
chain_hook() {
  local name=$1 input=$2 dir own target
  shift 2
  dir="$(git config hooks.chainPath)"
  case $? in
    0) ;;
    1) return 0 ;;
    *) echo "$name: cannot read hooks.chainPath" >&2; return 1 ;;
  esac
  [ -n "$dir" ] || return 0
  case "$dir" in "~/"*) dir="$HOME/${dir#\~/}" ;; esac
  [ -x "$dir/$name" ] || return 0
  own="$(cd "$HOOKS" 2>/dev/null && pwd -P)"
  target="$(cd "$dir" 2>/dev/null && pwd -P)" || return 0
  [ "$own" = "$target" ] && return 0
  "$dir/$name" "$@" < "$input"
}
