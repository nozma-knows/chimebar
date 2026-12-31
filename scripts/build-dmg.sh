#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${AGENTPULSE_DIST_DIR:-$PWD/dist}"
app="$out/AgentPulse.app"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
tools="$PWD/.build/dmg-tools"
if [[ ! -x "$tools/bin/dmgbuild" ]]; then
  python3 -m venv "$tools"
  "$tools/bin/python" -m pip install dmgbuild==1.6.5 ds-store==1.3.1 mac-alias==2.2.2
fi
work="$(mktemp -d "$PWD/.build/installer.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Sources/AgentPulse/Brand.swift scripts/InstallerArt.swift -o "$work/draw"
"$work/draw" "$work"
"$tools/bin/dmgbuild" -s scripts/dmg-settings.py -D app="$app" -D art="$work" AgentPulse "$work/AgentPulse.dmg"
hdiutil verify "$work/AgentPulse.dmg" >/dev/null
mv "$work/AgentPulse.dmg" "$out/AgentPulse-$version.dmg"
echo "Built $out/AgentPulse-$version.dmg"
