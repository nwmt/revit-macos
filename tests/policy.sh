#!/usr/bin/env bash
# The rules of the git hooks for this repository, in a throwaway one. Usage: tests/policy.sh
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
n=0; fails=0
R="$T/repo"
git init -q -b main "$R" && cd "$R" || exit 1
cp -R "$ROOT/.githooks" . || exit 1
git config user.name test && git config user.email test@example.com && git config core.hooksPath .githooks || exit 1
git add -A && git commit -q -m "chore: init" || { echo "FAIL the hooks refuse their own files"; exit 1; }
printf '# a comment\n\nzzwd\n' > .git/info/denylist

result() { # <label> <problem or empty>
  n=$((n + 1))
  if [ -z "$2" ]; then echo "ok   $1"; else fails=$((fails + 1)); echo "FAIL $1: $2"; sed 's/^/     /' "$T/out"; fi
}
check() { # <rule or ok> <path>, content on stdin: the verdict of check-tree on that one staged file
  local want=$1 path=$2 sha rc
  sha="$(git hash-object -w --stdin)" && git read-tree HEAD &&
    git update-index --add --cacheinfo "100644,$sha,$path" || { result "$path" "cannot stage it"; return; }
  .githooks/check-tree --index > "$T/out" 2>&1; rc=$?
  case "$want:$rc" in
    ok:0) result "allowed: $path" "" ;;
    ok:*) result "allowed: $path" "refused" ;;
    *:1) if grep -q "^check-tree: $want: " "$T/out"; then result "$want: $path" ""; else result "$want: $path" "refused by another rule"; fi ;;
    *) result "$want: $path" "not refused (exit $rc)" ;;
  esac
}
text() { check "$1" "$2" <<<"${3:-x}"; }
png() { printf '\211PNG\r\n\032\n'; head -c "${1:-64}" /dev/zero; }

for f in internal/notes.md Internal/a.md logs/a.txt toolchain/a build/a.txt dist/a.txt installers/a.txt \
  installers/revit2027/README.md installers/Setup.exe; do text forbidden-path "$f"; done
for f in installers/README.md installers/CHECKSUMS.txt app/build/a.txt "a b.txt"; do text ok "$f"; done
for e in exe msi msp msu dll sys 7z zip cab iso dmg pkg tar gz xz lic rvt rfa rte log dmp DLL; do
  text forbidden-extension "tools/a.$e"
done
for f in "$(printf 'caf\303\251.txt')" "$(printf 'a\tb.txt')" 'a"b.txt' 'a\b.txt'; do text file-name "$f"; done

png | check ok docs/images/a.png
printf '\377\330\377\340\000' | check ok docs/images/a.jpg
for f in docs/a.png docs/images/sub/a.png docs/images/a.PNG docs/images/a.gif; do png | check image-path "$f"; done
printf '\211PNGxxxx\000' | check image-signature docs/images/a.png
png 1048576 | check image-too-large docs/images/a.png
printf 'a\000b' | check binary docs/images/a.bin
for f in a.txt a.lock x/package-lock.json; do yes a | head -c 1048577 | check too-large "$f"; done

for f in revit scripts/lib/cxwine tools/a.sh; do
  text bash-syntax "$f" 'if true; then'
  text bash-name-utf8 "$f" "$(printf 'echo $name\342\200\246')"
  text ok "$f" "$(printf 'echo ${name}\342\200\246')"
done

text english-only a.md "$(printf '\321\202\320\265\321\201\321\202')"
at=@ users=Users
text personal-data a.md "someone${at}company.org"
text personal-data a.md "/$users/john/x"
text personal-data a.md "C:\\$users\\john\\x"
text ok a.md 'C:\users\crossover\x'
text personal-data a.md xzzwdova
text personal-data xzzwdova.md

commit() { # <ok or refused> <label> <file text> <message>
  local rc
  git reset -q --hard main; printf '%s\n' "$3" > a.txt; git add a.txt
  git commit -q -m "$4" > "$T/out" 2>&1; rc=$?
  case "$1:$rc" in ok:0|refused:[1-9]*) result "commit $1: $2" "" ;; *) result "commit $1: $2" "exit $rc" ;; esac
}
git switch -q -c feat/x
commit ok "a plain change" text "feat(app): add x"
commit refused "a message without a type" text "add x"
commit refused "a message not in English" text "$(printf 'feat: \321\202\320\265\321\201\321\202')"
commit refused "a signature of an AI tool" text "$(printf 'feat: x\n\n\360\237\244\226 Generated with [Claude Code](https://example.com)')"
commit refused "an AI co-author" text "$(printf 'feat: x\n\nCo-Authored-By: Claude <noreply@example.com>')"
if command -v gitleaks >/dev/null 2>&1; then
  secret="ghp_$(LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 36)"
  commit refused "a secret in a file" "token = \"$secret\"" "feat: x"
  commit refused "a secret in the message" text "feat: x $secret"
else echo "SKIP secrets: gitleaks not found"; fi

echo "$((n - fails))/$n passed"
[ $fails = 0 ]
