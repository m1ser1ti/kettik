#!/bin/bash
# Environment check. Only reads the system state, installs nothing.
set -u

ok=0; missing=0
pass() { printf '  [OK]   %s\n' "$1"; ok=$((ok+1)); }
fail() { printf '  [NO]   %s\n' "$1"; missing=$((missing+1)); }
info() { printf '  [i]    %s\n' "$1"; }

echo "== Hardware =="
arch=$(uname -m)
chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "unknown")
if [ "$arch" = "arm64" ]; then pass "Apple Silicon: $chip"; else fail "Apple Silicon required, found: $arch ($chip)"; fi

ram_gb=$(( $(sysctl -n hw.memsize) / 1073741824 ))
if [ "$ram_gb" -ge 16 ]; then pass "RAM: ${ram_gb} GB"
elif [ "$ram_gb" -ge 8 ]; then info "RAM: ${ram_gb} GB (enough for light games; heavy ones need 16+)"
else fail "RAM: ${ram_gb} GB (too little)"; fi

free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
if [ "$free_gb" -ge 50 ]; then pass "Free disk space: ${free_gb} GB"
else info "Free disk space: ${free_gb} GB (50+ recommended)"; fi

echo "== System =="
os_ver=$(sw_vers -productVersion)
os_major=${os_ver%%.*}
if [ "$os_major" -ge 14 ]; then pass "macOS $os_ver"; else fail "macOS $os_ver (D3DMetal needs 14+)"; fi

if /usr/bin/pgrep -q oahd 2>/dev/null || [ -f /Library/Apple/usr/share/rosetta/rosetta ]; then
  pass "Rosetta 2 installed"
else
  fail "Rosetta 2 (install: softwareupdate --install-rosetta --agree-to-license)"
fi

if xcode-select -p >/dev/null 2>&1; then pass "Xcode Command Line Tools: $(xcode-select -p)"
else fail "Xcode Command Line Tools (install: xcode-select --install)"; fi

if [ -d /Applications/Xcode.app ]; then pass "Xcode.app (optional, useful for SwiftUI development)"
else info "Xcode.app not found (optional: Command Line Tools are enough to build)"; fi

if command -v swift >/dev/null 2>&1; then pass "Swift: $(swift --version 2>&1 | head -1)"
else fail "Swift (comes with the Xcode Command Line Tools)"; fi

echo "== Tools =="
if command -v brew >/dev/null 2>&1; then
  pass "Homebrew (ARM): $(brew --prefix)"
else
  fail "Homebrew (https://brew.sh)"
fi
if [ -x /usr/local/bin/brew ]; then pass "Homebrew x86 (/usr/local) — needed to build GPTK"
else info "Homebrew x86 (/usr/local) not found — only needed to build GPTK from source"; fi

echo "== Wine and graphics =="
found_wine=0
for w in wine wine64 wine-stable; do
  if command -v "$w" >/dev/null 2>&1; then pass "$w: $(command -v "$w")"; found_wine=1; fi
done
for app in "/Applications/CrossOver.app" "/Applications/Whisky.app" "/Applications/Sikarugir Creator.app" "/Applications/Kegworks.app" "/Applications/Heroic.app" "/Applications/Wine Stable.app" "/Applications/Game Porting Toolkit.app"; do
  [ -d "$app" ] && { pass "Found: $app"; found_wine=1; }
done
[ "$found_wine" -eq 0 ] && fail "Wine not found (install the builds through Heroic, see README)"

d3dmetal=$(/usr/bin/mdfind -name "D3DMetal.framework" 2>/dev/null | head -1)
if [ -n "$d3dmetal" ]; then pass "D3DMetal: $d3dmetal"; else info "D3DMetal not found (optional, provides DX11/DX12)"; fi

echo
echo "Summary: $ok ready, $missing missing"
[ "$missing" -eq 0 ]
