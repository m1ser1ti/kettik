#!/bin/bash
# Собирает build/Kettik.app из Swift-пакета: релизная сборка, Info.plist, локальная подпись.
# Запуск: bash scripts/make_app.sh, затем open build/Kettik.app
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
# Командная строка кладётся внутрь приложения под другим именем: файловая система macOS
# не различает регистр, и «kettik» затёр бы основной бинарник «Kettik».
cp "$BIN_DIR/kettik" "$APP/Contents/MacOS/kettik-cli"

# Тестовые Windows-программы для команд «kettik-cli doctor» и «kettik-cli bench».
# Собираются scripts/build_tests.sh (нужен mingw-w64).
for tool in api_probe.exe bench_test.exe; do
  if [ -f "$ROOT/build/$tool" ]; then
    cp "$ROOT/build/$tool" "$APP/Contents/Resources/$tool"
  else
    echo "Предупреждение: нет build/$tool, соответствующая команда в приложении работать не будет" >&2
  fi
done

# Значок собирает scripts/import_icon.swift из картинки Resources/AppIcon-source.jpg
# (прежний рисованный вариант — scripts/make_icon.swift); готовый файл хранится в Resources/.
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "Предупреждение: нет Resources/AppIcon.icns, у приложения будет значок по умолчанию" >&2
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
    <key>CFBundleDevelopmentRegion</key><string>ru</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Локальная подпись без сертификата: приложение запускается на этом Mac.
# Для раздачи другим людям нужна подпись Developer ID и нотаризация.
# Служебные атрибуты Finder (например, com.apple.FinderInfo) подпись не допускает.
xattr -cr "$APP"
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "Предупреждение: подписать не удалось" >&2

echo "Готово: $APP"
