# Install steps: our fixes for Wine inside Revit — shims, Microsoft's RichEdit, DXVK for Direct3D 9, the WebView2
# browser, the Downloads folder, the PDF printer — and Retina and Mac keys. Nothing changes an Autodesk file on disk.
# Sourced by scripts/run-steps.sh.

step_ncryptshim() { # Wine's ncrypt cannot import a private ECDSA P-256 key (ECCPRIVATEBLOB) → assert in
  # PersistenceDB\DataIntegrity.cpp:52 and "unrecoverable error" at startup. Our ncrypt.dll (tools/shims/ncryptshim), for
  # Revit.exe only
  ensure_shim ncryptshim || return 1
  cp "$(shim_dir)/ncryptshim/ncrypt.dll" "$RD/ncrypt.dll" || return 1
  app_override Revit.exe ncrypt || return 1
  detail "Revit $YEAR\\ncrypt.dll + AppDefaults\\Revit.exe ncrypt=native,builtin"
}

shim_pair_refresh() { # rvtfix and tlbpin come from one release: the cursor cache moved from one to the other. Whichever
  # of them the bottle has (by its files, not the profile) gets this release's file, before the step puts in its own.
  # Microsoft's own msls31.dll (no forwarders) is not tlbpin and stays. 1, with nothing written, if a shim is not there
  local s32="$B/drive_c/windows/system32"
  ensure_shim ncryptshim && ensure_shim rvtfix && ensure_shim tlbpin || return 1
  if [ -f "$RD/rvtfix.dll" ]; then cp "$(shim_dir)/ncryptshim/ncrypt.dll" "$(shim_dir)/rvtfix/rvtfix.dll" "$RD/" || return 1; fi
  # each copy of tlbpin where it is, one apart from the other (an old bottle may have it in system32 only)
  ! python3 -I -B "$ROOT/tools/bottleread.py" forwarder "$RD/msls31.dll" msls31_ms || cp "$(shim_dir)/tlbpin/msls31.dll" "$RD/msls31.dll" || return 1
  ! python3 -I -B "$ROOT/tools/bottleread.py" forwarder "$s32/msls31.dll" msls31_ms || cp "$(shim_dir)/tlbpin/msls31.dll" "$s32/msls31.dll" || return 1
  return 0
}
step_rvtfix() { # Wine fixes inside the Revit process (tools/shims/rvtfix, loaded by our ncrypt.dll: run after ncryptshim),
  # made in memory: drag and drop on another process's window (WebView2 start screen), WebView2 and CefSharp browser
  # flags, OGSDeviceDX11.dll loading d3dwp.dll (warpshim), USER32!IsWindow for DesktopMFC.dll, text on Wine's own
  # RichEdit, the cursor position cache. Bottles from before patched those two files on disk: the originals (.orig) go
  # back. RVTFIX_ENV (profile): bottle settings for it
  local f
  shim_pair_refresh || return 1
  for f in OGSDeviceDX11.dll DesktopMFC.dll; do [ ! -f "$RD/$f.orig" ] || mv -f "$RD/$f.orig" "$RD/$f" || return 1; done
  cp "$(shim_dir)/ncryptshim/ncrypt.dll" "$(shim_dir)/rvtfix/rvtfix.dll" "$RD/" || return 1
  [ ${#RVTFIX_ENV[@]} -eq 0 ] || bottle_env "${RVTFIX_ENV[@]}" || return 1
  detail "rvtfix.dll + ncrypt.dll (loads rvtfix) → Revit $YEAR${RVTFIX_ENV[0]:+; ${RVTFIX_ENV[*]}}"
}

step_warpshim() { # the material browser needs a D3D11 WARP device, which D3DMetal lacks ("Can't get OGS device …
  # Material Browser dialog can't be created"). d3dwp.dll (tools/shims/d3dwp) asks for HARDWARE instead; rvtfix
  # makes OGSDeviceDX11.dll load it. Material previews come from AdPreviewGenerator.exe, a process of its own ("OGS
  # ERROR: no virtual device", then a crash): our version.dll loads rvtfix.dll from Revit's folder there too
  ensure_shim d3dwp || return 1
  cp "$(shim_dir)/d3dwp/d3dwp.dll" "$RD/d3dwp.dll" || return 1
  wv2fix_install AdPreviewGenerator.exe || return 1
  detail "d3dwp.dll → Revit $YEAR (rvtfix points OGSDeviceDX11.dll at it); AppDefaults AdPreviewGenerator.exe version=native,builtin"
}

step_wbemshim() { # WMI: several async queries on one IWbemServices (tools/shims/wbemshim); Revit's System Inventory crashes
  # without it. Changes the CLSID_WbemLocator registration: all 64-bit processes in the bottle get it
  ensure_shim wbemshim || return 1
  cp "$(shim_dir)/wbemshim/wbemshim.dll" "$B/drive_c/windows/system32/wbem/wbemshim.dll" || return 1
  w reg add 'HKLM\Software\Classes\CLSID\{4590F811-1D3A-11D0-891F-00AA004B2E24}\InprocServer32' /ve \
    /d 'C:\windows\system32\wbem\wbemshim.dll' /f || return 1
  detail "CLSID_WbemLocator (x64) → system32\\wbem\\wbemshim.dll"
}

step_richedit() { # Microsoft's x64 RichEdit (Windows 7 SP1) for Revit.exe: TOM in Wine's RichEdit is stubs, and text
  # in views crashes Revit. msftedit and riched20 delay-load msls31 and usp10; x64 msls31 comes from a licensed
  # Windows 7/10 x64 PC (installers/README.md). msftedit goes into system32 only: Revit looks in its own folder first,
  # but the system32 copy is already loaded by then, and a second copy fails to register its window classes
  local rx="$DATA/installers/redist/win7sp1/x64" dll dir
  [ -f "$rx/riched20.dll" ] || "$ROOT/scripts/get-win7-richedit.sh" || return 1
  [ -f "$rx/msls31.dll" ] || { echo "no $rx/msls31.dll (x64, from a licensed Windows 7/10 x64 PC)"; return 1; }
  rm -f "$RD/msftedit.dll"
  for dll in "${RICHEDIT[@]}"; do
    dir="$RD"; [ "$dll" = msftedit ] && dir=""
    put_native_dll "$dll" "$rx/$dll.dll" "$dir" Revit.exe || return 1
  done
  detail "${RICHEDIT[*]} → Revit $YEAR + system32 (AppDefaults Revit.exe native,builtin)"
}

step_tlbpin() { # LoadRegTypeLib(LIBID_tom) cache for Revit.exe (tools/shims/tlbpin, built as msls31.dll, forwards to
  # Microsoft's msls31_ms.dll): otherwise the TOM typelib is parsed again for every text and views are created 2–3×
  # slower. Run after richedit
  local rx="$DATA/installers/redist/win7sp1/x64" d
  shim_pair_refresh || return 1
  for d in "$B/drive_c/windows/system32" "$RD"; do cp "$rx/msls31.dll" "$d/msls31_ms.dll" || return 1; done
  put_native_dll msls31 "$(shim_dir)/tlbpin/msls31.dll" "$RD" || return 1
  app_override Revit.exe msls31_ms || return 1
  detail "msls31.dll (shim: TOM cache) → msls31_ms.dll"
}

step_wineriched() { # Revit's text on Wine's own RichEdit (rvtfix fix 18) needs every text DLL to be Wine's: a Microsoft
  # riched20 or msls31 left by a package, a copy by hand or an override would take its place. Checks, changes nothing
  local bad
  bad="$(wine_text_check "$B" "$RD")" && { detail "${WINE_TEXT_DLLS[*]}: Wine's own"; return 0; }
  printf '%s\n' "$bad"
  echo "Text DLLs that are not Wine's are in this bottle. Make it again: ./revit rebuild $YEAR$(bottle_sfx "$NAME" "$YEAR")"
  detail "not Wine's: $(cut -d: -f1 <<<"$bad" | sort -u | tr '\n' ' ' | sed 's/ $//')"
  return 1
}
step_d3d9dxvk() { # Direct3D 9 (WPF panels, OGS DX9) through wined3d → GL_INVALID_FRAMEBUFFER_OPERATION and a crash:
  # DXVK's d3d9.dll for Revit.exe instead. Its "Wine builtin DLL" marker would make Wine load its own d3d9: the copy
  # gets another marker (tools/pe_mark.py)
  local dx="$RUN_DIR/d3d9-dxvk-native.dll"
  python3 -I "$ROOT/tools/pe_mark.py" "$CX/lib/dxvk/x86_64-windows/d3d9.dll" "$dx" "DXVK native  DLL" || return 1
  put_native_dll d3d9 "$dx" "$RD" Revit.exe || return 1
  detail "DXVK d3d9.dll → Revit $YEAR + system32 (AppDefaults Revit.exe d3d9=native,builtin)"
}

wv2fix_install() { # tools/shims/wv2fix as version.dll in system32, native for the exes given ($@); it also loads
  # rvtfix.dll that sits next to the exe. Used by wv2fix, warpshim and Enscape 4 (addins)
  local s32="$B/drive_c/windows/system32" orig="$RUN_DIR/version_orig.dll"
  ensure_shim wv2fix || return 1
  # version_orig.dll: Wine's builtin version.dll without the marker (otherwise the loader swaps it), our DLL forwards to it
  python3 -I "$ROOT/tools/pe_mark.py" "$CX/lib/wine/x86_64-windows/version.dll" "$orig" "Wine orig    DLL" || return 1
  cp "$orig" "$s32/version_orig.dll.new" && mv -f "$s32/version_orig.dll.new" "$s32/version_orig.dll" || return 1
  put_native_dll version "$(shim_dir)/wv2fix/version.dll" "" "$@" || return 1
  rm -f "$B/drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application/"[0-9]*/version*.dll   # an older variant
}

step_wv2fix() { # the WebView2 browser inside Revit crashes ("holding USER lock") when a window nested in Revit's
  # changes (Chromium's redraw lock, CrossOver 26.3): the start screen "reloads", the 2027 Project Browser stays empty.
  # tools/shims/wv2fix skips that change and flushes the window first. The browser loads system DLLs only from system32
  wv2fix_install msedgewebview2.exe || return 1
  detail "version.dll (+ version_orig.dll) → system32; AppDefaults msedgewebview2.exe version=native,builtin"
}

step_downloads() { # Load Autodesk Family stays at 100%: the WebView2 browser saves the family into Downloads first, then
  # moves it where Revit asked. In the bottle Downloads is CrossOver's link to the Mac's ~/Downloads, which macOS privacy
  # protection does not let Wine list: the browser cannot find its own file, drops the download, and the family never
  # loads. Windows' Downloads folder (FOLDERID_Downloads) → a folder inside the bottle; the link itself stays
  local k='HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer' id='{374DE290-123F-4565-9164-39C4925E467B}'
  mkdir -p "$B/drive_c/users/crossover/AppData/Local/Downloads" || return 1
  w reg add "$k\\User Shell Folders" /v "$id" /t REG_EXPAND_SZ /d '%USERPROFILE%\AppData\Local\Downloads' /f || return 1
  w reg add "$k\\Shell Folders" /v "$id" /t REG_SZ /d 'C:\users\crossover\AppData\Local\Downloads' /f || return 1
  detail "Downloads (Windows) → C:\\users\\crossover\\AppData\\Local\\Downloads"
}

steel_set_off() { # the manifests go to the bottle's own folder; a file Autodesk's packages brought back goes too
  local a s f m
  a="$(steel_active "$B" "$YEAR")"; s="$(steel_stash "$B")"; read -r -a m <<<"$(steel_manifests "$YEAR")"
  mkdir -p "$s" || return 1
  for f in "${m[@]}"; do
    if [ -f "$s/$f" ]; then rm -f "$a/$f" || return 1
    else mv "$a/$f" "$s/$f" || return 1; fi
  done
}
steel_reapply() { # after packages were delivered: a bottle set to off stays off; a bottle never set is left alone
  local s f had=0 m
  s="$(steel_stash "$B")"; read -r -a m <<<"$(steel_manifests "$YEAR")"
  for f in "${m[@]}"; do [ -f "$s/$f" ] && had=1; done
  [ "$had" = 1 ] || return 0
  [ "$(steel_state "$B" "$YEAR")" != missing ] || { echo "a Steel Connections manifest is missing: ./revit rebuild"; return 1; }
  steel_set_off
}
step_steel() { # Models with links wait 1 to 3 minutes on first open: Steel Connections asks SQL LocalDB, which the bottle
  # has not got, and SqlClient retries until its timeout (2027). On 2020 SqlClient fails at once, Wine's token has no
  # TokenRestrictedSids, and Revit quits when it draws a view with steel connections. Revit's own add-in settings leave built-in add-ins alone, so
  # off moves its two manifests out of the add-in's folder and on puts them back; no Autodesk file changes.
  # REVIT_STEEL=on|off; empty (an install): keep what the bottle has. Revit must be closed (bottle_guard)
  local mode="${REVIT_STEEL:-}" a s f m
  a="$(steel_active "$B" "$YEAR")"; s="$(steel_stash "$B")"; read -r -a m <<<"$(steel_manifests "$YEAR")"
  case "$mode" in
    "") steel_reapply; return ;;
    on|off) ;;
    *) echo "unknown REVIT_STEEL=$mode (on, off)"; return 1 ;;
  esac
  case "$(steel_state "$B" "$YEAR")" in   # before anything moves: a lost file must not turn into a half-done switch
    missing|none) echo "a Steel Connections manifest is missing: ./revit rebuild"; return 1 ;;
  esac
  if [ "$mode" = off ]; then steel_set_off || return 1
  else
    for f in "${m[@]}"; do
      [ ! -f "$s/$f" ] || mv -f "$s/$f" "$a/$f" || return 1
    done
    rmdir "$s" 2>/dev/null
  fi
  detail "Steel Connections $mode"
}

extras_apply() { # $1 = on | off: the profile's EXTRAS manifests (AddIns\<folder>\<file>) out of Revit's AddIns or back.
  # Off: one Autodesk's packages brought back goes too. On: a manifest that is in place again wins, one whose add-in
  # folder is gone stays away. Prints how many are away
  local s m n=0 a
  s="$(extras_stash "$B")"
  for m in ${EXTRAS[@]+"${EXTRAS[@]}"}; do
    a="$RD/AddIns/$m"
    if [ "$1" = off ] && [ -f "$a" ]; then
      mkdir -p "$(dirname "$s/$m")" && mv -f "$a" "$s/$m" || return 1
    elif [ "$1" = on ] && [ -f "$s/$m" ] && [ -d "$(dirname "$a")" ]; then
      if [ -f "$a" ]; then rm -f "$s/$m"; else mv "$s/$m" "$a"; fi || return 1
    fi
    [ ! -f "$s/$m" ] || n=$((n + 1))
  done
  [ ! -d "$s" ] || find "$s" -depth -type d -empty -delete
  echo "$n"
}
extras_reapply() { # after packages were delivered: a bottle set to off stays off; one never set waits for step extras
  [ -f "$B/revit-macos/extras" ] && [ "$(extras_mode "$B")" = off ] || return 0
  extras_apply off > /dev/null
}
step_extras() { # Built-in add-ins for work an architect on a Mac does not do here, or that need Autodesk's cloud: energy
  # and structural analysis, Worksharing Monitor, FormIt, Forma, Autodesk Assistant, carbon analysis, cloud rendering,
  # Twinmotion (EXTRAS in the profile); fewer add-ins load at start. Off (the default) moves their manifests to
  # revit-macos/extras-off in the bottle, on puts them back; no Autodesk file changes. Revit's add-in settings do not
  # cover built-in add-ins. REVIT_EXTRAS=on|off; empty (an install): what the bottle had, off if never set. Revit must
  # be closed (bottle_guard)
  local mode="${REVIT_EXTRAS:-}" n
  [ ${#EXTRAS[@]} -gt 0 ] || { skip "no EXTRAS for Revit $YEAR"; return 0; }
  [ -n "$mode" ] || mode="$(extras_mode "$B")"
  case "$mode" in on|off) ;; *) echo "unknown REVIT_EXTRAS=$mode (on, off)"; return 1 ;; esac
  [ -f "$RD/Revit.exe" ] || { echo "no Revit.exe in this bottle: ./revit rebuild"; return 1; }
  n="$(extras_apply "$mode")" || return 1
  mkdir -p "$B/revit-macos" && echo "$mode" > "$B/revit-macos/extras" || return 1
  detail "built-in extras $mode: $n of ${#EXTRAS[@]} manifests away"
  [ "$mode" = off ] || [ "$n" = 0 ] || { echo "$n manifests stay away: their add-in folders are gone (./revit rebuild)"; return 1; }
}

settings_saved() { # $1 = user.reg or system.reg, $2 = key as the file writes it (Software\\Wine\\Mac Driver), $3 = the
  # value's line ("RetinaMode"="y"), or -"Name": no such value there (nor the key). Names and keys in any case, as Wine.
  # Through ENVIRON: awk -v would read the backslashes as escapes
  K="[$2]" V="$3" awk 'BEGIN { key = tolower(ENVIRON["K"]); want = ENVIRON["V"]; gone = substr(want, 1, 1) == "-"
      if (gone) { name = tolower(substr(want, 2)) "=" } else { name = tolower(substr(want, 1, index(want, "=")))
        val = substr(want, index(want, "=") + 1) } }
    /^\[/ { sec = (tolower(substr($0, 1, length(key))) == key) ; next }
    sec && tolower(substr($0, 1, length(name))) == name { seen = 1; if (!gone && substr($0, length(name) + 1) == val) hit = 1 }
    END { exit gone ? seen : !hit }' "$1" 2>/dev/null || return 1
}
settings_wait() { # $@ = "<file>|<key>|<line>" for settings_saved. wineserver writes the registry to disk on exit and every
  # 30 s; ./revit doctor and the RFO benchmark read the files. Waits up to 45 s for what this step wrote, outside an
  # install (nothing reads the files right after it there). Sets SAVE_NOTE when they are not on disk yet
  local i p f k l ok
  SAVE_NOTE=""
  [ -z "${INSTALL_PARENT:-}" ] || return 0
  for i in $(seq 1 "${SETTINGS_SAVE_WAIT:-45}"); do
    ok=1
    for p in "$@"; do
      f="${p%%|*}"; k="${p#*|}"; l="${k#*|}"; k="${k%%|*}"
      settings_saved "$B/$f" "$k" "$l" || { ok=0; break; }
    done
    [ $ok = 0 ] || return 0
    sleep 1
  done
  SAVE_NOTE=" (Wine has not saved them to disk yet: ./revit doctor may show the old ones for a minute)"
}

step_retina() { # Revit is blurry on a Retina screen: Wine sees the screen at half its pixels and 96 DPI, and macOS
  # scales it up. RetinaMode gives Wine all the pixels, LogPixels 192 keeps the layout the same size (Revit is DPI-aware);
  # Wine reads both when a program starts. REVIT_RETINA=on (default) | compact (144: smaller text, more room) | off
  local m d k='HKCU\Control Panel\Desktop' f='HKLM\System\CurrentControlSet\Hardware Profiles\Current\Software\Fonts'
  case "${REVIT_RETINA:-on}" in
    on) m=y; d=192 ;; compact) m=y; d=144 ;; off) m=n; d=96 ;;
    *) echo "unknown REVIT_RETINA=$REVIT_RETINA (on, compact, off)"; return 1 ;;
  esac
  w reg add 'HKCU\Software\Wine\Mac Driver' /v RetinaMode /d "$m" /f || return 1
  w reg add "$k" /v LogPixels /t REG_DWORD /d "$d" /f || return 1
  w reg add "$f" /v LogPixels /t REG_DWORD /d "$d" /f || return 1
  settings_wait "user.reg|Software\\\\Wine\\\\Mac Driver|\"RetinaMode\"=\"$m\"" \
    "user.reg|Control Panel\\\\Desktop|\"LogPixels\"=dword:$(printf %08x "$d")" \
    "system.reg|System\\\\CurrentControlSet\\\\Hardware Profiles\\\\Current\\\\Software\\\\Fonts|\"LogPixels\"=dword:$(printf %08x "$d")"
  detail "RetinaMode=$m, LogPixels=$d$SAVE_NOTE"
}

step_mackeys() { # Wine maps Cmd to Alt: Cmd alone opens the ribbon's KeyTips, Cmd+S opens a ribbon tab. Cmd → Ctrl
  # (Cmd+Z, S, C, V), left Option → Alt (KeyTips), right Option still types characters. Wine reads these from
  # AppDefaults\Revit.exe first: values there are removed. REVIT_KEYS=mac (default) | windows (Wine's default)
  local v n rc app='HKCU\Software\Wine\AppDefaults\Revit.exe\Mac Driver' saved=()
  case "${REVIT_KEYS:-mac}" in mac) v=y ;; windows) v=n ;; *) echo "unknown REVIT_KEYS=$REVIT_KEYS (mac, windows)"; return 1 ;; esac
  for n in LeftCommandIsCtrl RightCommandIsCtrl LeftOptionIsAlt; do
    w reg query "$app" /v "$n" >/dev/null 2>&1; rc=$?
    case "$rc" in
      0) w reg delete "$app" /v "$n" /f || return 1
         saved+=("user.reg|Software\\\\Wine\\\\AppDefaults\\\\Revit.exe\\\\Mac Driver|-\"$n\"") ;;
      1) ;;
      *) echo "reg query returned $rc"; return 1 ;;
    esac
  done
  for n in LeftCommandIsCtrl RightCommandIsCtrl LeftOptionIsAlt; do
    w reg add 'HKCU\Software\Wine\Mac Driver' /v "$n" /d "$v" /f || return 1
    saved+=("user.reg|Software\\\\Wine\\\\Mac Driver|\"$n\"=\"$v\"")
  done
  settings_wait "${saved[@]}"
  if [ "$v" = y ]; then detail "Cmd → Ctrl, left Option → Alt$SAVE_NOTE"
  else detail "Cmd → Alt, Option types characters (Wine's default)$SAVE_NOTE"; fi
}

step_theme() { # Revit 2027 with "Use system setting" takes light or dark from the bottle's Windows theme (Personalize
  # AppsUseLightTheme), which Wine does not take from the Mac. themeset.exe (tools/shims/themeset) sets it and tells a
  # running Revit; it goes into the bottle with the mode in a file next to it, which the Revit app, ./revit theme and
  # the menu bar app read. REVIT_THEME=mac (default: follow the Mac; CanvasTheme=1 is the tested pair) | light | dark
  # (fixed). Revit must be closed: it writes Revit.ini when it quits. Outside an install the Revit app is made again
  local mode="${REVIT_THEME:-mac}" d="$B/drive_c/Program Files/revit-macos" t v keys f n=0 rc
  case "$mode" in
    mac) t="$(mac_appearance)"; keys=(AppFrame.FollowSystemColorTheme=1 Colors.CanvasTheme=1) ;;
    light|dark) t="$mode"; v=1; [ "$mode" = dark ] && v=0
      keys=(AppFrame.FollowSystemColorTheme=0 AppFrame.Theme=$v Colors.CanvasTheme=$v) ;;
    *) echo "unknown REVIT_THEME=$mode (mac, light, dark)"; return 1 ;;
  esac
  ensure_shim themeset || return 1
  mkdir -p "$d" || return 1
  cp "$(shim_dir)/themeset/themeset.exe" "$d/themeset.exe.new" && mv -f "$d/themeset.exe.new" "$d/themeset.exe" || return 1
  printf '%s\n' "$mode" > "$d/theme.new" && mv -f "$d/theme.new" "$d/theme" || return 1
  for f in "$B/drive_c/ProgramData/Autodesk/RVT $YEAR/UserDataCache/Revit.ini" \
           "$B/drive_c/users/crossover/AppData/Roaming/Autodesk/Revit/Autodesk Revit $YEAR/Revit.ini"; do
    [ -f "$f" ] || continue
    python3 -I "$ROOT/tools/revitini.py" "$f" "${keys[@]}" || return 1
    n=$((n + 1))
  done
  w "C:\\Program Files\\revit-macos\\themeset.exe" "$t"; rc=$?
  [ $rc = 0 ] || [ $rc = 3 ] || { echo "themeset.exe returned $rc"; return 1; }   # 3: a Revit window did not answer
  v=1; [ "$t" = dark ] && v=0
  settings_wait "user.reg|Software\\\\Microsoft\\\\Windows\\\\CurrentVersion\\\\Themes\\\\Personalize|\"AppsUseLightTheme\"=dword:0000000$v"
  if [ -z "${INSTALL_PARENT:-}" ]; then "$ROOT/scripts/make-apps.sh" "$YEAR" "$NAME" --revit-only || return 1; fi
  if [ "$mode" = mac ]; then detail "theme follows the Mac ($t now); Revit.ini: $n file(s)$SAVE_NOTE"
  else detail "theme fixed: $mode; Revit.ini: $n file(s)$SAVE_NOTE"; fi
}

pdf_port_script() { # the printer port runs this path for every print job; it is stored in the bottle, so it must not
  # point into the app (moving the app would break printing): with a data folder of its own, a copy lives there
  if [ "$DATA" = "$ROOT" ]; then echo "$ROOT/scripts/ps2pdf-port.sh"; return 0; fi
  # the content into a new file: a copy (even cp -X) keeps the quarantine attribute of a downloaded app
  mkdir -p "$DATA/libexec" && cat "$ROOT/scripts/ps2pdf-port.sh" > "$DATA/libexec/ps2pdf-port.sh.new" \
    && chmod +x "$DATA/libexec/ps2pdf-port.sh.new" && mv -f "$DATA/libexec/ps2pdf-port.sh.new" "$DATA/libexec/ps2pdf-port.sh" \
    && echo "$DATA/libexec/ps2pdf-port.sh"
}

step_pdfprinter() { # "Revit PDF": Wine's PostScript driver + tools/shims/pdfprinter/revitpdf.ppd (A4…A0, ARCH), port
  # REVITPDF: → |scripts/ps2pdf-port.sh (Ghostscript → ~/Documents/Revit-PDF). The Mac has no CUPS queues, and without
  # a printer Revit does not open Print or Page Setup
  local note="" port
  ensure_shim pdfprinter || return 1
  mkdir -p "$B/drive_c/rvt-pdf" "$B/drive_c/windows/system32/spool/drivers/x64/3" || return 1
  cp "$(shim_dir)/pdfprinter/add_printer.exe" "$ROOT/tools/shims/pdfprinter/revitpdf.ppd" "$B/drive_c/rvt-pdf/" || return 1
  # Wine's AddPrinterDriverEx copies only wineps.drv, and wineps looks for the PPD in the driver folder
  cp "$ROOT/tools/shims/pdfprinter/revitpdf.ppd" "$B/drive_c/windows/system32/spool/drivers/x64/3/revitpdf.ppd" || return 1
  w reg add 'HKLM\Software\Microsoft\Windows NT\CurrentVersion\Ports' /v 'REVITPDF:' /t REG_SZ /d '' /f || return 1
  port="$(pdf_port_script)" || return 1
  w reg add 'HKCU\Software\Wine\Printing\Spooler' /v 'REVITPDF:' /t REG_SZ /d "|$(sh_path "$port")" /f || return 1
  w regsvr32 /s wineps.drv   # its code says nothing under Wine; add_printer fails below if the driver is missing
  w 'C:\rvt-pdf\add_printer.exe' 'Revit PDF' 'C:\rvt-pdf\revitpdf.ppd' 'REVITPDF:' || return 1
  command -v gs >/dev/null || [ -x /opt/homebrew/bin/gs ] || note=" (no Ghostscript: .ps instead of .pdf; brew install ghostscript)"
  detail "Revit PDF → REVITPDF: → $(tilde "$port")$note"
}

step_gdrive() { # Projects from Windows link files by absolute paths on Google Drive's G: (G:\Shared drives\…), which the
  # bottle does not have. tools/gdrive.py gives it G:: drive_g/ with a link per folder name (My Drive, Shared drives,
  # Other computers, and second names such as the ru preset's) into ~/Library/CloudStorage/GoogleDrive-<account>.
  # A new bottle gets G: in new-bottle.sh, before Wine first starts: Wine lists a drive only if it was there when its
  # wineserver started. Here, under install.sh, the step only reports; from ./revit set it sets G: up or removes it.
  # REVIT_GDRIVE=auto|off|again|<email>, REVIT_GDRIVE_NAMES (spec: internal/docs/specs/2026-10-29-gdrive-letter.md).
  # gdrive.py prints no email and no path of an account folder
  local args=() rc=0 adv where="$YEAR$(bottle_sfx "$NAME" "$YEAR")"
  if [ -z "${INSTALL_PARENT:-}" ]; then
    [ -n "${REVIT_GDRIVE:-}" ] && args+=(--mode "$REVIT_GDRIVE")
    [ -n "${REVIT_GDRIVE_NAMES+x}" ] && args+=(--names "$REVIT_GDRIVE_NAMES")
    python3 -I "$ROOT/tools/gdrive.py" apply "$B" ${args[@]+"${args[@]}"}; rc=$?
  fi
  adv="$(python3 -I "$ROOT/tools/gdrive.py" advice "$B" "$where")" || return 1
  echo "$adv"; detail "${adv#*$'\t'}"
  return $rc
}
