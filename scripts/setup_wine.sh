#!/bin/bash
# Manual launching of Windows programs without the GUI.
# Downloads and installs nothing: uses Wine builds already on disk.
#
#   setup_wine.sh detect                        list detected Wine builds
#   setup_wine.sh init <bottle> [runtime]       create a bottle (Wine prefix)
#   setup_wine.sh run  <bottle> <exe> [args...] run a program, the log is written to a file
#   setup_wine.sh kill <bottle>                 stop all processes of a bottle
#   setup_wine.sh dxvk <bottle>                 install DXVK into a bottle (DX10/11 through Vulkan)
#
# Variables: BOTTLES_DIR (where bottles live), WINE_TOOLS_DIR (where to look for builds),
#            WINEDEBUG, MTL_HUD_ENABLED=1 (Metal FPS counter).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BOTTLES_DIR="${BOTTLES_DIR:-$SCRIPT_DIR/../bottles}"
WINE_TOOLS_DIR="${WINE_TOOLS_DIR:-$HOME/Library/Application Support/heroic/tools}"

die() { echo "Error: $*" >&2; exit 1; }

# Prints the path to the wine directory (the one with bin/ and lib/) for a runtime identifier.
runtime_root() {
  case "$1" in
    gptk)         echo "$WINE_TOOLS_DIR/game-porting-toolkit/Game-Porting-Toolkit-latest/Contents/Resources/wine" ;;
    crossover)    echo "$WINE_TOOLS_DIR/wine/Wine-Crossover-latest/Contents/Resources/wine" ;;
    staging)      echo "$WINE_TOOLS_DIR/wine/Wine-Staging-macOS-latest/Contents/Resources/wine" ;;
    staging-dxmt) echo "$WINE_TOOLS_DIR/wine/Wine-Staging-macOS-latest-DXMT/Contents/Resources/wine" ;;
    *) return 1 ;;
  esac
}

# Prints the path to the wine executable for a runtime identifier.
runtime_bin() {
  local root; root="$(runtime_root "$1")" || die "unknown runtime: $1"
  if   [ -x "$root/bin/wine64" ] && [ "$1" = "gptk" ]; then echo "$root/bin/wine64"
  elif [ -x "$root/bin/wine" ];   then echo "$root/bin/wine"
  elif [ -x "$root/bin/wine64" ]; then echo "$root/bin/wine64"
  else die "build '$1' not found in $root"
  fi
}

cmd_detect() {
  local found=0 id root bin
  for id in gptk crossover staging staging-dxmt; do
    root="$(runtime_root "$id")"
    if [ -x "$root/bin/wine" ] || [ -x "$root/bin/wine64" ]; then
      bin="$(runtime_bin "$id")"
      printf '%-13s %s\n' "$id" "$("$bin" --version 2>/dev/null | head -1)"
      found=1
    fi
  done
  [ "$found" -eq 1 ] || die "no Wine builds found in $WINE_TOOLS_DIR"
}

# Sets up the environment for a bottle: WINE, WINEPREFIX, WINESERVER, LOG_DIR.
load_bottle() {
  local name="$1"
  BOTTLE="$BOTTLES_DIR/$name"
  [ -f "$BOTTLE/runtime" ] || die "bottle '$name' has not been created (first: init $name)"
  RUNTIME="$(cat "$BOTTLE/runtime")"
  WINE="$(runtime_bin "$RUNTIME")"
  export WINEPREFIX="$BOTTLE/prefix"
  export WINESERVER="$(dirname "$WINE")/wineserver"
  export WINEDEBUG="${WINEDEBUG:-fixme-all}"
  LOG_DIR="$BOTTLE/logs"
  mkdir -p "$LOG_DIR"
}

cmd_init() {
  local name="${1:-}" runtime="${2:-staging}"
  [ -n "$name" ] || die "specify a bottle name"
  runtime_bin "$runtime" >/dev/null
  mkdir -p "$BOTTLES_DIR/$name"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  [ -f "$BOTTLES_DIR/$name/runtime" ] && die "bottle '$name' already exists"
  echo "$runtime" > "$BOTTLES_DIR/$name/runtime"
  load_bottle "$name"
  echo "Creating bottle '$name' (runtime: $RUNTIME) in $BOTTLE"
  # mscoree/mshtml are disabled during init so Wine doesn't show the Mono/Gecko install windows.
  WINEDLLOVERRIDES="mscoree,mshtml=" "$WINE" wineboot --init >"$LOG_DIR/init.log" 2>&1 \
    || die "wineboot failed, see $LOG_DIR/init.log"
  "$WINESERVER" --wait
  [ -f "$WINEPREFIX/system.reg" ] || die "prefix was not created, see $LOG_DIR/init.log"
  echo "Done. Log: $LOG_DIR/init.log"
}

cmd_run() {
  local name="${1:-}"; shift || true
  [ -n "$name" ] && [ $# -ge 1 ] || die "usage: run <bottle> <exe> [args...]"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  load_bottle "$name"
  local log="$LOG_DIR/run-$(date +%Y%m%d-%H%M%S).log"
  echo "Running: $* (runtime: $RUNTIME), log: $log" >&2
  local code=0
  "$WINE" "$@" 2>"$log" || code=$?
  echo "Exit code: $code" >&2
  return "$code"
}

# Installs DXVK (DirectX 10/11 → Vulkan → MoltenVK) into a bottle. The original DLLs are kept as *.orig.
cmd_dxvk() {
  local name="${1:-}"
  [ -n "$name" ] || die "specify a bottle name"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  load_bottle "$name"
  local src
  src="$(ls -d "$WINE_TOOLS_DIR"/dxvk-macOS/dxvk-macOS-*/ 2>/dev/null | head -1)"
  [ -d "${src}x64" ] || die "DXVK not found in $WINE_TOOLS_DIR/dxvk-macOS"
  local pair arch dst dll
  for pair in "x64:system32" "x32:syswow64"; do
    arch="${pair%%:*}"; dst="$WINEPREFIX/drive_c/windows/${pair##*:}"
    [ -d "$dst" ] || continue
    for dll in d3d11.dll d3d10core.dll; do
      [ -f "${src}${arch}/$dll" ] || continue
      [ -f "$dst/$dll" ] && [ ! -f "$dst/$dll.orig" ] && cp "$dst/$dll" "$dst/$dll.orig"
      cp "${src}${arch}/$dll" "$dst/$dll"
    done
  done
  for dll in d3d11 d3d10core; do
    "$WINE" reg add 'HKCU\Software\Wine\DllOverrides' /v "$dll" /d native /f >>"$LOG_DIR/dxvk.log" 2>&1
  done
  "$WINESERVER" --wait
  echo "DXVK installed into bottle '$name' from $(basename "$src")"
}

cmd_kill() {
  local name="${1:-}"
  [ -n "$name" ] || die "specify a bottle name"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  load_bottle "$name"
  "$WINESERVER" -k 2>/dev/null || true
  echo "Processes of bottle '$name' stopped"
}

case "${1:-}" in
  detect) cmd_detect ;;
  init)   shift; cmd_init "$@" ;;
  run)    shift; cmd_run "$@" ;;
  kill)   shift; cmd_kill "$@" ;;
  dxvk)   shift; cmd_dxvk "$@" ;;
  *)      sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
