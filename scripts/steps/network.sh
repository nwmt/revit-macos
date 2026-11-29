#!/usr/bin/env bash
# Revit 2027 without internet (spec: internal/docs/specs/2026-11-29-network-offline-design.md).

CFGCACHE_WIN='C:\ProgramData\revit-macos\rvtcfg'
cfgcache_dir() { echo "$B/drive_c/ProgramData/revit-macos/rvtcfg"; }
cfgcache_have() { ls "$(cfgcache_dir)"/*_config.json >/dev/null 2>&1; }   # Revit saved its cloud config there

step_cfgcache() { # Revit 2027's Home asks rvtcfg.autodesk.com for its cloud config each time it shows; with no answer (no
  # internet) it retries for about a minute, then the window stops answering. One setting in Revit.exe.config
  # (appSettings ConfigCacheFolder, read by Autodesk.Revit.Config.Client) makes Revit save the config it downloads
  # into C:\ProgramData\revit-macos\rvtcfg and read it from there when the download fails. The only Autodesk file the
  # install changes: the original stays in <bottle>/revit-macos/backup/Revit.exe.config.orig (tools/revitconfig.py)
  local out
  [ -f "$RD/Revit.exe.config" ] || { echo "no Revit.exe.config in this bottle: ./revit rebuild"; return 1; }
  out="$(python3 -I "$ROOT/tools/revitconfig.py" "$RD/Revit.exe.config" "$B/revit-macos/backup/Revit.exe.config.orig" \
    ConfigCacheFolder "$CFGCACHE_WIN")" || return 1
  mkdir -p "$(cfgcache_dir)" || return 1
  detail "Revit.exe.config ConfigCacheFolder=$CFGCACHE_WIN: $out"
}

network_mode() { local m; m="$(cat "$1/revit-macos/network" 2>/dev/null)"; [ "$m" = offline ] && echo offline || echo online; }

step_network() { # REVIT_NETWORK=online (the default) | offline: offline, the Revit app and ./revit debug start the
  # bottle with no internet (scripts/offline-start.sh under macOS sandbox-exec: only this Mac itself, localhost, is
  # reachable). The mode is the file revit-macos/network, which they read at each start. Offline needs the config
  # cache (step cfgcache) filled by one start with internet first: without it Home hangs. Empty (an install): the
  # bottle's mode stays, nothing else. Revit must be closed and the bottle stopped (./revit set checks)
  local mode="${REVIT_NETWORK:-}"
  [ -n "$mode" ] || { detail "network $(network_mode "$B")"; return 0; }
  case "$mode" in online|offline) ;; *) echo "unknown REVIT_NETWORK=$mode (online, offline)"; return 1 ;; esac
  if [ "$mode" = offline ]; then
    [ -x /usr/bin/sandbox-exec ] || { echo "this Mac has no /usr/bin/sandbox-exec"; return 1; }
    step_cfgcache || return 1
    cfgcache_have || { echo "Revit has not saved its cloud config yet: start Revit $YEAR once with internet, open Home, quit, then set network=offline again"; return 1; }
    if [ -z "${INSTALL_PARENT:-}" ]; then "$ROOT/scripts/make-apps.sh" "$YEAR" "$NAME" --revit-only || return 1; fi
  fi
  mkdir -p "$B/revit-macos" && printf '%s\n' "$mode" > "$B/revit-macos/network.new" \
    && mv -f "$B/revit-macos/network.new" "$B/revit-macos/network" || return 1
  detail "network $mode"
}
