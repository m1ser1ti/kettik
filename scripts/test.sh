#!/bin/bash
# Runs the unit tests. Xcode isn't required: the tests use Swift Testing,
# which ships with the Command Line Tools (xcode-select --install).
#
#   bash scripts/test.sh                                   all fast tests on a fake Wine
#   bash scripts/test.sh --filter BottleManagerTests       one suite
#   KETTIK_REAL_WINE=1 bash scripts/test.sh --filter RealWineTests   end-to-end tests on a real Wine
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEV="$(xcode-select -p)"

# Xcode finds Swift Testing by itself. With the Command Line Tools the path has to be given explicitly.
FLAGS=()
if [ ! -d "$DEV/Platforms/MacOSX.platform" ]; then
  FRAMEWORKS="$DEV/Library/Developer/Frameworks"
  LIBS="$DEV/Library/Developer/usr/lib"
  [ -d "$FRAMEWORKS/Testing.framework" ] || {
    echo "Error: $FRAMEWORKS/Testing.framework not found (update the Command Line Tools)" >&2; exit 1; }
  FLAGS=(-Xswiftc -F -Xswiftc "$FRAMEWORKS" -Xlinker -F -Xlinker "$FRAMEWORKS"
         -Xlinker -rpath -Xlinker "$FRAMEWORKS" -Xlinker -rpath -Xlinker "$LIBS")
fi

cd "$ROOT"
exec swift test ${FLAGS[@]+"${FLAGS[@]}"} "$@"
