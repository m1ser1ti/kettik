#!/bin/bash
# M1: ручной запуск Windows-программ без GUI.
# Ничего не скачивает и не устанавливает: использует сборки Wine, которые уже есть на диске.
#
#   setup_wine.sh detect                        список найденных сборок Wine
#   setup_wine.sh init <бутылка> [runtime]      создать бутылку (Wine prefix)
#   setup_wine.sh run  <бутылка> <exe> [арг...] запустить программу, лог пишется в файл
#   setup_wine.sh kill <бутылка>                остановить все процессы бутылки
#   setup_wine.sh dxvk <бутылка>                поставить DXVK в бутылку (DX10/11 через Vulkan)
#
# Переменные: BOTTLES_DIR (где лежат бутылки), WINE_TOOLS_DIR (где искать сборки),
#             WINEDEBUG, MTL_HUD_ENABLED=1 (счётчик FPS Metal).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BOTTLES_DIR="${BOTTLES_DIR:-$SCRIPT_DIR/../bottles}"
WINE_TOOLS_DIR="${WINE_TOOLS_DIR:-$HOME/Library/Application Support/heroic/tools}"

die() { echo "Ошибка: $*" >&2; exit 1; }

# Печатает путь к каталогу wine (тот, где bin/ и lib/) для runtime-идентификатора.
runtime_root() {
  case "$1" in
    gptk)         echo "$WINE_TOOLS_DIR/game-porting-toolkit/Game-Porting-Toolkit-latest/Contents/Resources/wine" ;;
    crossover)    echo "$WINE_TOOLS_DIR/wine/Wine-Crossover-latest/Contents/Resources/wine" ;;
    staging)      echo "$WINE_TOOLS_DIR/wine/Wine-Staging-macOS-latest/Contents/Resources/wine" ;;
    staging-dxmt) echo "$WINE_TOOLS_DIR/wine/Wine-Staging-macOS-latest-DXMT/Contents/Resources/wine" ;;
    *) return 1 ;;
  esac
}

# Печатает путь к исполняемому файлу wine для runtime-идентификатора.
runtime_bin() {
  local root; root="$(runtime_root "$1")" || die "неизвестный runtime: $1"
  if   [ -x "$root/bin/wine64" ] && [ "$1" = "gptk" ]; then echo "$root/bin/wine64"
  elif [ -x "$root/bin/wine" ];   then echo "$root/bin/wine"
  elif [ -x "$root/bin/wine64" ]; then echo "$root/bin/wine64"
  else die "сборка '$1' не найдена в $root"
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
  [ "$found" -eq 1 ] || die "сборки Wine не найдены в $WINE_TOOLS_DIR"
}

# Выставляет окружение для бутылки: WINE, WINEPREFIX, WINESERVER, LOG_DIR.
load_bottle() {
  local name="$1"
  BOTTLE="$BOTTLES_DIR/$name"
  [ -f "$BOTTLE/runtime" ] || die "бутылка '$name' не создана (сначала: init $name)"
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
  [ -n "$name" ] || die "укажи имя бутылки"
  runtime_bin "$runtime" >/dev/null
  mkdir -p "$BOTTLES_DIR/$name"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  [ -f "$BOTTLES_DIR/$name/runtime" ] && die "бутылка '$name' уже есть"
  echo "$runtime" > "$BOTTLES_DIR/$name/runtime"
  load_bottle "$name"
  echo "Создаю бутылку '$name' (runtime: $RUNTIME) в $BOTTLE"
  # mscoree/mshtml отключены на время init, чтобы Wine не показывал окна установки Mono/Gecko.
  WINEDLLOVERRIDES="mscoree,mshtml=" "$WINE" wineboot --init >"$LOG_DIR/init.log" 2>&1 \
    || die "wineboot завершился с ошибкой, см. $LOG_DIR/init.log"
  "$WINESERVER" --wait
  [ -f "$WINEPREFIX/system.reg" ] || die "prefix не создан, см. $LOG_DIR/init.log"
  echo "Готово. Лог: $LOG_DIR/init.log"
}

cmd_run() {
  local name="${1:-}"; shift || true
  [ -n "$name" ] && [ $# -ge 1 ] || die "использование: run <бутылка> <exe> [арг...]"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  load_bottle "$name"
  local log="$LOG_DIR/run-$(date +%Y%m%d-%H%M%S).log"
  echo "Запуск: $* (runtime: $RUNTIME), лог: $log" >&2
  local code=0
  "$WINE" "$@" 2>"$log" || code=$?
  echo "Код выхода: $code" >&2
  return "$code"
}

# Ставит DXVK (DirectX 10/11 → Vulkan → MoltenVK) в бутылку. Исходные DLL сохраняются как *.orig.
cmd_dxvk() {
  local name="${1:-}"
  [ -n "$name" ] || die "укажи имя бутылки"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  load_bottle "$name"
  local src
  src="$(ls -d "$WINE_TOOLS_DIR"/dxvk-macOS/dxvk-macOS-*/ 2>/dev/null | head -1)"
  [ -d "${src}x64" ] || die "DXVK не найден в $WINE_TOOLS_DIR/dxvk-macOS"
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
  echo "DXVK установлен в бутылку '$name' из $(basename "$src")"
}

cmd_kill() {
  local name="${1:-}"
  [ -n "$name" ] || die "укажи имя бутылки"
  BOTTLES_DIR="$(cd "$BOTTLES_DIR" && pwd)"
  load_bottle "$name"
  "$WINESERVER" -k 2>/dev/null || true
  echo "Процессы бутылки '$name' остановлены"
}

case "${1:-}" in
  detect) cmd_detect ;;
  init)   shift; cmd_init "$@" ;;
  run)    shift; cmd_run "$@" ;;
  kill)   shift; cmd_kill "$@" ;;
  dxvk)   shift; cmd_dxvk "$@" ;;
  *)      sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
