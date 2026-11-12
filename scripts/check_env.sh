#!/bin/bash
# M0: проверка окружения. Только читает состояние системы, ничего не устанавливает.
set -u

ok=0; missing=0
pass() { printf '  [OK]   %s\n' "$1"; ok=$((ok+1)); }
fail() { printf '  [НЕТ]  %s\n' "$1"; missing=$((missing+1)); }
info() { printf '  [i]    %s\n' "$1"; }

echo "== Железо =="
arch=$(uname -m)
chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "неизвестно")
if [ "$arch" = "arm64" ]; then pass "Apple Silicon: $chip"; else fail "Нужен Apple Silicon, найдено: $arch ($chip)"; fi

ram_gb=$(( $(sysctl -n hw.memsize) / 1073741824 ))
if [ "$ram_gb" -ge 16 ]; then pass "RAM: ${ram_gb} ГБ"
elif [ "$ram_gb" -ge 8 ]; then info "RAM: ${ram_gb} ГБ (хватит для лёгких игр, для тяжёлых нужно 16+)"
else fail "RAM: ${ram_gb} ГБ (мало)"; fi

free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
if [ "$free_gb" -ge 50 ]; then pass "Свободно на диске: ${free_gb} ГБ"
else info "Свободно на диске: ${free_gb} ГБ (желательно 50+)"; fi

echo "== Система =="
os_ver=$(sw_vers -productVersion)
os_major=${os_ver%%.*}
if [ "$os_major" -ge 14 ]; then pass "macOS $os_ver"; else fail "macOS $os_ver (для D3DMetal нужна 14+)"; fi

if /usr/bin/pgrep -q oahd 2>/dev/null || [ -f /Library/Apple/usr/share/rosetta/rosetta ]; then
  pass "Rosetta 2 установлена"
else
  fail "Rosetta 2 (установка: softwareupdate --install-rosetta --agree-to-license)"
fi

if xcode-select -p >/dev/null 2>&1; then pass "Xcode Command Line Tools: $(xcode-select -p)"
else fail "Xcode Command Line Tools (установка: xcode-select --install)"; fi

if [ -d /Applications/Xcode.app ]; then pass "Xcode.app (нужен для SwiftUI-приложения)"
else info "Xcode.app не найден (понадобится на этапе M3, бесплатно в App Store)"; fi

if command -v swift >/dev/null 2>&1; then pass "Swift: $(swift --version 2>&1 | head -1)"
else fail "Swift (ставится вместе с Xcode CLT)"; fi

echo "== Инструменты =="
if command -v brew >/dev/null 2>&1; then
  pass "Homebrew (ARM): $(brew --prefix)"
else
  fail "Homebrew (https://brew.sh)"
fi
if [ -x /usr/local/bin/brew ]; then pass "Homebrew x86 (/usr/local) — нужен для сборки GPTK"
else info "Homebrew x86 (/usr/local) не найден — нужен только для сборки GPTK из исходников"; fi

echo "== Wine и графика =="
found_wine=0
for w in wine wine64 wine-stable; do
  if command -v "$w" >/dev/null 2>&1; then pass "$w: $(command -v "$w")"; found_wine=1; fi
done
for app in "/Applications/CrossOver.app" "/Applications/Whisky.app" "/Applications/Sikarugir Creator.app" "/Applications/Kegworks.app" "/Applications/Heroic.app" "/Applications/Wine Stable.app" "/Applications/Game Porting Toolkit.app"; do
  [ -d "$app" ] && { pass "Найдено: $app"; found_wine=1; }
done
[ "$found_wine" -eq 0 ] && fail "Wine не найден (ставится на этапе M1)"

d3dmetal=$(/usr/bin/mdfind -name "D3DMetal.framework" 2>/dev/null | head -1)
if [ -n "$d3dmetal" ]; then pass "D3DMetal: $d3dmetal"; else info "D3DMetal не найден (опционально, даёт DX11/DX12)"; fi

echo
echo "Итог: готово $ok, не хватает $missing"
[ "$missing" -eq 0 ]
