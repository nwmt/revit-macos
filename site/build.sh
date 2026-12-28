#!/usr/bin/env bash
# Builds the project page into <folder>: site/build.sh <folder>
# The app's name, minimum macOS and repository come from app/app.conf, the picture from docs/images/.
set -euo pipefail
[ $# = 1 ] || { echo "Usage: site/build.sh <folder>" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; OUT="$1"
. "$ROOT/app/app.conf"
GH="https://github.com/$APP_REPO"
mkdir -p "$OUT"
[ ! "$OUT/index.html" -ef "$ROOT/site/index.html" ] || { echo "Choose another folder: site/ holds the template" >&2; exit 2; }
sed -e "s|@APP_NAME@|$APP_NAME|g" -e "s|@APP_REPO@|$APP_REPO|g" -e "s|@MACOS@|${APP_MIN_MACOS%.0}|g" \
  -e "s|@DMG_URL@|$GH/releases/latest/download/${APP_NAME// /-}.dmg|g" -e "s|@DOCS@|$GH/blob/main|g" \
  -e "s|@SITE_URL@|https://${APP_REPO%%/*}.github.io/${APP_REPO#*/}|g" "$ROOT/site/index.html" > "$OUT/index.html"
if grep -nE '@[A-Z_]+@' "$OUT/index.html"; then echo "site/index.html: unknown placeholder" >&2; exit 1; fi
links="$(grep -oE "$GH/blob/main/[^\"#]+" "$OUT/index.html" | sed "s|$GH/blob/main/||" | sort -u)"
while IFS= read -r p; do
  [ -f "$ROOT/$p" ] || { echo "site/index.html links to $p, which does not exist" >&2; exit 1; }
done <<<"$links"
cp "$ROOT/docs/images/revit-2027-on-mac.jpg" "$ROOT/app/icon.svg" "$OUT/"
echo ">> $OUT/index.html"
