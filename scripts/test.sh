#!/bin/bash
# Запуск юнит-тестов. Xcode не нужен: тесты написаны на Swift Testing,
# а эта библиотека входит в Command Line Tools (xcode-select --install).
#
#   bash scripts/test.sh                                   все быстрые тесты на поддельном Wine
#   bash scripts/test.sh --filter BottleManagerTests       один набор
#   KETTIK_REAL_WINE=1 bash scripts/test.sh --filter RealWineTests   сквозные тесты на настоящем Wine
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEV="$(xcode-select -p)"

# В Xcode Swift Testing находится сам. В Command Line Tools путь к нему нужно указать явно.
FLAGS=()
if [ ! -d "$DEV/Platforms/MacOSX.platform" ]; then
  FRAMEWORKS="$DEV/Library/Developer/Frameworks"
  LIBS="$DEV/Library/Developer/usr/lib"
  [ -d "$FRAMEWORKS/Testing.framework" ] || {
    echo "Ошибка: не найден $FRAMEWORKS/Testing.framework (обнови Command Line Tools)" >&2; exit 1; }
  FLAGS=(-Xswiftc -F -Xswiftc "$FRAMEWORKS" -Xlinker -F -Xlinker "$FRAMEWORKS"
         -Xlinker -rpath -Xlinker "$FRAMEWORKS" -Xlinker -rpath -Xlinker "$LIBS")
fi

cd "$ROOT"
exec swift test ${FLAGS[@]+"${FLAGS[@]}"} "$@"
