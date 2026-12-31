# The rules of .githooks/policy.sh, each on one staged file of a sandbox.

revit_check() { # <rule or ok> <path>, content on stdin
  local want=$1 path=$2 sha
  sha="$(in_repo "$SB" git hash-object -w --stdin)" && in_repo "$SB" git read-tree HEAD &&
    in_repo "$SB" git update-index --add --cacheinfo "100644,$sha,$path" || { setup_failed "stage $path"; return; }
  if [ "$want" = ok ]; then expect_ok "allowed: $path" check_index "$SB"; else
    expect_rc 1 "$want: $path" check_index "$SB"
    expect_output "$want is the reason: $path" "^check-tree: $want: "
  fi
}
revit_text() { revit_check "$1" "$2" <<<"${3:-x}"; }
revit_png() { printf '\211PNG\r\n\032\n'; head -c "${1:-64}" /dev/zero; }

test_revit_paths() {
  local SB f e
  SB="$(new_sandbox "$(cat "$ROOT/.githooks/policy.sh")")"
  for f in internal/notes.md Internal/a.md logs/a.txt toolchain/a build/a.txt dist/a.txt installers/a.txt \
    installers/revit2027/README.md installers/Setup.exe; do revit_text forbidden-path "$f"; done
  for f in installers/README.md installers/CHECKSUMS.txt app/build/a.txt "a b.txt"; do revit_text ok "$f"; done
  for e in exe msi msp msu dll sys 7z zip cab iso dmg pkg tar gz xz lic rvt rfa rte log dmp DLL; do
    revit_text forbidden-extension "tools/a.$e"
  done
  for f in "$(printf 'caf\303\251.txt')" "$(printf 'a\tb.txt')" 'a"b.txt' 'a\b.txt'; do revit_text file-name "$f"; done
}

test_revit_content() {
  local SB f
  SB="$(new_sandbox "$(cat "$ROOT/.githooks/policy.sh")")"
  revit_png | revit_check ok docs/images/a.png
  printf '\377\330\377\340\000' | revit_check ok docs/images/a.jpg
  for f in docs/a.png docs/images/sub/a.png docs/images/a.PNG docs/images/a.gif; do
    revit_png | revit_check image-path "$f"
  done
  printf '\211PNGxxxx\000' | revit_check image-signature docs/images/a.png
  revit_png 1048576 | revit_check image-too-large docs/images/a.png
  printf 'a\000b' | revit_check binary docs/images/a.bin
  for f in a.txt a.lock x/package-lock.json; do yes a | head -c 1048577 | revit_check too-large "$f"; done

  revit_text bash-syntax revit 'if true; then'
  revit_text bash-name-utf8 revit "$(printf 'echo $name\342\200\246')"
  revit_text ok revit "$(printf 'echo ${name}\342\200\246')"
}
