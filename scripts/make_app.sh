#!/bin/bash
# Builds build/Kettik.app from the Swift package: release build, Info.plist, local signature.
# Usage: bash scripts/make_app.sh, then open build/Kettik.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Kettik.app"
VERSION="0.1.0"

cd "$ROOT"
swift build -c release --product KettikApp
swift build -c release --product kettik
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/KettikApp" "$APP/Contents/MacOS/Kettik"
# The command-line tool goes inside the app under a different name: the macOS file system
# is case-insensitive, and "kettik" would overwrite the main "Kettik" binary.
cp "$BIN_DIR/kettik" "$APP/Contents/MacOS/kettik-cli"

# Windows test programs for the "kettik-cli doctor" and "kettik-cli bench" commands.
# Built by scripts/build_tests.sh (requires mingw-w64).
for tool in api_probe.exe bench_test.exe; do
  if [ -f "$ROOT/build/$tool" ]; then
    cp "$ROOT/build/$tool" "$APP/Contents/Resources/$tool"
  else
    echo "Warning: build/$tool is missing, the corresponding command in the app won't work" >&2
  fi
done

# The icon is built by scripts/import_icon.swift from Resources/AppIcon-source.jpg
# (the earlier drawn version is scripts/make_icon.swift); the finished file lives in Resources/.
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "Warning: Resources/AppIcon.icns is missing, the app will get the default icon" >&2
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Kettik</string>
    <key>CFBundleDisplayName</key><string>Kettik</string>
    <key>CFBundleIdentifier</key><string>local.kettik.app</string>
    <key>CFBundleExecutable</key><string>Kettik</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Local ad-hoc signature without a certificate: the app runs on this Mac.
# Distributing it to others requires a Developer ID signature and notarization.
# Finder metadata attributes (such as com.apple.FinderInfo) are not allowed when signing.
xattr -cr "$APP"
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "Warning: signing failed" >&2

echo "Done: $APP"
