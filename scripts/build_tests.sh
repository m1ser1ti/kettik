#!/bin/bash
# Builds the Windows test programs from tests/*.c into build/*.exe (64-bit Windows binaries).
# Requires the mingw-w64 compiler: brew install mingw-w64
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CC=x86_64-w64-mingw32-gcc
command -v "$CC" >/dev/null || { echo "Error: $CC not found (brew install mingw-w64)" >&2; exit 1; }

mkdir -p "$ROOT/build"
"$CC" -O2 -Wall -Wextra -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -o "$ROOT/build/gfx_test.exe" "$ROOT/tests/gfx_test.c" \
  -ld3d11 -ld3dcompiler -ldxgi -ldxguid -luuid -lwinmm -static
echo "Built: $ROOT/build/gfx_test.exe"

"$CC" -O2 -Wall -Wextra -Wno-missing-field-initializers -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -o "$ROOT/build/api_probe.exe" "$ROOT/tests/api_probe.c" -ladvapi32 -static
echo "Built: $ROOT/build/api_probe.exe"

"$CC" -O2 -Wall -Wextra -Wno-missing-field-initializers -finput-charset=UTF-8 -fexec-charset=UTF-8 \
  -o "$ROOT/build/bench_test.exe" "$ROOT/tests/bench_test.c" \
  -ld3d11 -ld3dcompiler -ldxgi -ldxguid -luuid -static
echo "Built: $ROOT/build/bench_test.exe"
