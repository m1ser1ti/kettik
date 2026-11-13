#!/bin/bash
# Собирает tests/gfx_test.c в build/gfx_test.exe (64-битный Windows-бинарник).
# Нужен компилятор mingw-w64: brew install mingw-w64
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CC=x86_64-w64-mingw32-gcc
command -v "$CC" >/dev/null || { echo "Ошибка: не найден $CC (brew install mingw-w64)" >&2; exit 1; }

mkdir -p "$ROOT/build"
"$CC" -O2 -Wall -Wextra -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -o "$ROOT/build/gfx_test.exe" "$ROOT/tests/gfx_test.c" \
  -ld3d11 -ld3dcompiler -ldxgi -ldxguid -luuid -lwinmm -static
echo "Собрано: $ROOT/build/gfx_test.exe"

"$CC" -O2 -Wall -Wextra -Wno-missing-field-initializers -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -o "$ROOT/build/api_probe.exe" "$ROOT/tests/api_probe.c" -ladvapi32 -static
echo "Собрано: $ROOT/build/api_probe.exe"

"$CC" -O2 -Wall -Wextra -Wno-missing-field-initializers -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -o "$ROOT/build/bench_test.exe" "$ROOT/tests/bench_test.c" \
  -ld3d11 -ld3dcompiler -ldxgi -ldxguid -luuid -static
echo "Собрано: $ROOT/build/bench_test.exe"
