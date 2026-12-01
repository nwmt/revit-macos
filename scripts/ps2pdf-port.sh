#!/bin/bash
# Port for the "Revit PDF" printer in the bottle: Wine pipes the PostScript job to stdin
# (HKCU\Software\Wine\Printing\Spooler "REVITPDF:" = "|<this script>"), we turn it into a PDF with Ghostscript.
# Output: $REVIT_PDF_DIR or ~/Documents/Revit-PDF. Without Ghostscript the .ps is saved there instead.
OUT="${REVIT_PDF_DIR:-$HOME/Documents/Revit-PDF}"; mkdir -p "$OUT"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
TS="$(date +%Y%m%d-%H%M%S)-$$"
TMP="$OUT/.job-$TS.ps"
cat > "$TMP"
# Document name from the %%Title DSC comment, if Wine wrote one. wineps writes the title in the bottle's ANSI code page
# (system.reg ACP; CrossOver sets WINEPREFIX), at most 128 bytes, and when a byte is not printable as (...) with \ooo
# octal escapes. Letters the code page lacks are "?" there (Cyrillic under 1252), so rvtfix (fix 17) starts such a job
# as "[rvtpdf <process>-<n>]" and writes "<label><tab><name in UTF-8>" to C:\rvt-pdf\titles.txt.
title_raw() {
  local -x LC_ALL=C; local t c out="" acp
  t="$(grep -a -m1 '^%%Title:' "$TMP" | tr -d '\r')"; t="${t#%%Title:}"; t="${t# }"
  if [[ $t =~ ^\[rvtpdf\ [0-9]+-[0-9]+\]$ ]]; then   # rvtfix's label: its line, or no name at all
    [ -f "${WINEPREFIX:-/nonexistent}/drive_c/rvt-pdf/titles.txt" ] &&
      awk -F'\t' -v k="$t" '"x" $1 == "x" k { n = $2 } END { printf "%s", n }' \
        "$WINEPREFIX/drive_c/rvt-pdf/titles.txt" | iconv -c -f UTF-8 -t UTF-8
    return
  fi
  if [[ $t == \(*\) ]]; then t="${t:1:${#t}-2}"
    while [[ $t =~ ^([^\\]*)\\([0-7][0-7][0-7])(.*)$ ]]; do
      printf -v c "\\${BASH_REMATCH[2]}"; out+="${BASH_REMATCH[1]}$c"; t="${BASH_REMATCH[3]}"; done; t="$out$t"; fi
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  acp="$(awk '/Nls\\\\Codepage\]/{f=1} f&&/^"ACP"=/{gsub(/[^0-9]/,"");print;exit}' "${WINEPREFIX:-/nonexistent}/system.reg" 2>/dev/null)"
  case "${acp:-1252}" in 65001) printf '%s' "$t" | iconv -c -f UTF-8 -t UTF-8 ;; *) printf '%s' "$t" | iconv -c -f "CP${acp:-1252}" -t UTF-8 ;; esac
}
# Non-ASCII text stays as it is; a run of ASCII outside letters, digits and ". _ -" (/, :, ?, control characters) becomes
# "_". At most 80 characters and 200 bytes (APFS allows 255 bytes, the time stamp and .pdf take 29), whole characters.
TITLE="$(title_raw 2>/dev/null | LC_ALL=C tr '\001-\037\177' '/' | LC_ALL=C sed -E "s/[^A-Za-z0-9._ $(printf '\200-\377')-]+/_/g")"
TITLE="$(LC_ALL=en_US.UTF-8; t="${TITLE:0:80}"; while [ "$(printf '%s' "$t" | wc -c)" -gt 200 ]; do t="${t%?}"; done
  printf '%s' "$t")"
NAME="${TITLE:+$TITLE-}$TS"
# Landscape: wineps keeps the page portrait, rotates the drawing and writes %%PageOrientation: Landscape.
# /PageByPage makes Ghostscript follow that comment and set /Rotate on the page (/None printed it sideways).
if command -v gs >/dev/null 2>&1; then
  gs -q -dSAFER -dBATCH -dNOPAUSE -sDEVICE=pdfwrite -dAutoRotatePages=/PageByPage -dCompatibilityLevel=1.6 \
     -sOutputFile="$OUT/$NAME.pdf" "$TMP" 2>>"$OUT/.ps2pdf.log" && rm -f "$TMP" || mv "$TMP" "$OUT/$NAME.ps"
else
  echo "$(date) ghostscript not found, saved $NAME.ps" >>"$OUT/.ps2pdf.log"; mv "$TMP" "$OUT/$NAME.ps"
fi
