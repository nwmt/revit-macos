# Project settings for the git hooks: only what differs from the engine defaults.
# Lists take one glob per line, and "*" also matches "/".

# Private notes, Autodesk installers and build output must never be published.
FORBID_PATHS='internal/*
logs/*
toolchain/*
build/*
dist/*
installers/*'
ALLOW_PATHS='installers/README.md
installers/CHECKSUMS.txt'
FORBID_EXT='msp
msu
sys
cab
tar
gz
xz
lic'
MAX_IMAGE_KB=1024
MAIN_GUARD_PATHS='tests/policy.sh'

# What the variables above cannot say. It runs per file under set -e.
policy_check_file() {
  local LC_ALL=C size denylist
  case "$2" in *[!\ -~]*|*[\"\\]*) printf 'file-name\t\tuse plain letters, digits, spaces and .-_ in the name\n' ;; esac

  # The engine lets lock files grow to 5120 KB.
  case "$2" in
    *.lock|package-lock.json|*/package-lock.json)
      size="$(git cat-file -s "$1")"
      if [ "$size" -gt 1048576 ]; then printf 'too-large\t\tshrink the lock file below 1024 KB\n'; fi ;;
  esac

  case "$2" in
    docs/images/*/*) ;;
    docs/images/*.jpg) return 0 ;;
    docs/images/*.png)
      if ! git cat-file blob "$1" | perl -0777 -ne '$ok = /^\x89PNG\r\n\x1a\n/; END { exit !$ok }'; then
        printf 'image-signature\n'
      fi
      return 0 ;;
  esac
  case "$2" in
    *.[Pp][Nn][Gg]|*.[Jj][Pp][Gg]|*.[Jj][Pp][Ee][Gg]|*.[Gg][Ii][Ff]|*.[Ww][Ee][Bb][Pp])
      printf 'image-path\t\tkeep pictures directly in docs/images/, as .png or .jpg\n'
      return 0 ;;
  esac

  # The engine finds a denylist word of under five characters only on its own, not inside a longer word.
  denylist="$(git rev-parse --git-common-dir)/info/denylist"
  if [ -f "$denylist" ]; then
    git cat-file blob "$1" | DENYLIST="$denylist" NAME="$2" perl -ne '
      BEGIN {
        open my $list, "<", $ENV{DENYLIST} or die "cannot read the denylist\n";
        @words = grep { /\S/ && !/^\s*#/ } map { s/[\r\n]+$//r } map { lc } <$list>;
        print "personal-data\t\trename the file\n" if grep { index(lc $ENV{NAME}, $_) >= 0 } @words;
      }
      my $line = lc;
      print "personal-data\t$.\n" if grep { index($line, $_) >= 0 } @words'
  fi

  # The engine checks shell syntax by the .sh extension and in scripts/ and .githooks/.
  if [ "$2" = revit ]; then
    if ! git cat-file blob "$1" | "$BASH" -n 2>/dev/null; then printf 'bash-syntax\n'; fi
    git cat-file blob "$1" | perl -ne 'print "bash-name-utf8\t$.\n" if /\$[A-Za-z_][A-Za-z0-9_]*[\x80-\xff]/'
  fi
}
