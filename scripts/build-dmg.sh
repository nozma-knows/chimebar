#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${AGENTPULSE_DIST_DIR:-$PWD/dist}"
app="$out/Chimebar.app"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
volume="Chimebar-$version"
# Finder's alias and bookmark include the mount path at packaging time.
# A second mount would append a machine-specific suffix to that path.
if [[ -e "/Volumes/$volume" ]]; then
  echo "Eject /Volumes/$volume before packaging this version." >&2
  exit 1
fi
tools="$PWD/.build/dmg-tools"
if [[ ! -x "$tools/bin/dmgbuild" ]]; then
  python3 -m venv "$tools"
  "$tools/bin/python" -m pip install dmgbuild==1.6.5 ds-store==1.3.1 mac-alias==2.2.2
fi
work="$(mktemp -d "$PWD/.build/installer.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library Sources/AgentPulse/Brand.swift scripts/InstallerArt.swift -o "$work/draw"
"$work/draw" "$work"
"$tools/bin/dmgbuild" -s scripts/dmg-settings.py -D app="$app" -D art="$work" "$volume" "$work/Chimebar.dmg"
hdiutil verify "$work/Chimebar.dmg" >/dev/null
mv "$work/Chimebar.dmg" "$out/Chimebar-$version.dmg"
echo "Built $out/Chimebar-$version.dmg"
