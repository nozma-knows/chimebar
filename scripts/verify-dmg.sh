#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${AGENTPULSE_DIST_DIR:-$PWD/dist}"
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
dmg="$out/AgentPulse-$version.dmg"
mount="$(mktemp -d)"
cleanup() {
  if [[ -d "$mount/AgentPulse.app" ]]; then hdiutil detach "$mount"; fi
  rmdir "$mount"
}
trap cleanup EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg" >/dev/null
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -f "$mount/.DS_Store" && -f "$mount/.background.tiff" ]]
app="$mount/AgentPulse.app"
codesign --verify --deep --strict "$app"
cmp "$app/Contents/Info.plist" "$out/AgentPulse.app/Contents/Info.plist"
cmp "$app/Contents/MacOS/AgentPulse" "$out/AgentPulse.app/Contents/MacOS/AgentPulse"
"$app/Contents/MacOS/AgentPulse" --demo --smoke-test
