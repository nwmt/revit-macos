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
# (system.reg ACP; CrossOver sets WINEPREFIX) and, when a byte is not printable, as (...) with \ooo octal escapes.
# Letters the code page lacks are "?" there (Cyrillic under 1252); rvtfix (fix 17) notes such names in Unicode in
# C:\rvt-pdf\titles.txt, one line per name: the code page bytes in hex, a tab, the name in UTF-8.
title_raw() {
  local -x LC_ALL=C; local raw t c out="" acp hex u
  raw="$(grep -a -m1 '^%%Title:' "$TMP" | tr -d '\r')"; raw="${raw#%%Title:}"; raw="${raw# }"; t="$raw"
  if [[ $t == \(*\) ]]; then t="${t:1:${#t}-2}"
    while [[ $t =~ ^([^\\]*)\\([0-7][0-7][0-7])(.*)$ ]]; do
      printf -v c "\\${BASH_REMATCH[2]}"; out+="${BASH_REMATCH[1]}$c"; t="${BASH_REMATCH[3]}"; done; t="$out$t"; fi
  if [ -n "$t" ] && [ -f "${WINEPREFIX:-/nonexistent}/drive_c/rvt-pdf/titles.txt" ]; then
    for c in "$t" "$raw"; do   # the last line noted for these bytes
      hex="$(printf '%s' "$c" | od -An -v -tx1 | tr -d ' \n')"
      u="$(awk -F'\t' -v h="$hex" '$1 == h { n = $2 } END { if (n != "") print n }' "$WINEPREFIX/drive_c/rvt-pdf/titles.txt")"
      [ -n "$u" ] && { printf '%s' "$u" | iconv -c -f UTF-8 -t UTF-8; return; }
    done
  fi
  t="${t#"${t%%[![:space:]]*}"}"; t="${t%"${t##*[![:space:]]}"}"
  acp="$(awk '/Nls\\\\Codepage\]/{f=1} f&&/^"ACP"=/{gsub(/[^0-9]/,"");print;exit}' "${WINEPREFIX:-/nonexistent}/system.reg" 2>/dev/null)"
  case "${acp:-1252}" in 65001) printf '%s' "$t" | iconv -c -f UTF-8 -t UTF-8 ;; *) printf '%s' "$t" | iconv -c -f "CP${acp:-1252}" -t UTF-8 ;; esac
}
# Keep letters and digits of any script; any other run (/, :, ?, control chars) becomes "_". 80 characters, not bytes.
TITLE="$(title_raw 2>/dev/null | LC_ALL=en_US.UTF-8 sed -E 's/[^[:alnum:]._ -]+/_/g')"
TITLE="$(LC_ALL=en_US.UTF-8; printf '%s' "${TITLE:0:80}")"
NAME="${TITLE:+$TITLE-}$TS"
# Landscape: wineps keeps the page portrait, rotates the drawing and writes %%PageOrientation: Landscape.
# /PageByPage makes Ghostscript follow that comment and set /Rotate on the page (/None printed it sideways).
if command -v gs >/dev/null 2>&1; then
  gs -q -dSAFER -dBATCH -dNOPAUSE -sDEVICE=pdfwrite -dAutoRotatePages=/PageByPage -dCompatibilityLevel=1.6 \
     -sOutputFile="$OUT/$NAME.pdf" "$TMP" 2>>"$OUT/.ps2pdf.log" && rm -f "$TMP" || mv "$TMP" "$OUT/$NAME.ps"
else
  echo "$(date) ghostscript not found, saved $NAME.ps" >>"$OUT/.ps2pdf.log"; mv "$TMP" "$OUT/$NAME.ps"
fi
