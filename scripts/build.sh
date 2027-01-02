#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${AGENTPULSE_DIST_DIR:-$PWD/dist}"
app="$out/Chimebar.app"
feed="${AGENTPULSE_FEED_URL:-}"
identity="${AGENTPULSE_SIGN_IDENTITY:--}"
if [[ -n "$feed" ]]; then
  python3 scripts/feed-url.py "$feed"
fi
swift build -c release --product Chimebar --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Chimebar"
sparkle="$PWD/.build/artifacts/sparkle/Sparkle"
mkdir -p "$out"
work="$(mktemp -d "$out/.assemble.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
bundle="$work/Chimebar.app"
mkdir -p "$bundle/Contents/"{MacOS,Resources,Frameworks}
./scripts/build-icon.sh "$bundle/Contents/Resources/Chimebar.icns"
install -m 644 collector/hooks.mjs "$bundle/Contents/Resources/"
install -m 644 Resources/Sounds/Chimebar{Chime,Bloom}.wav "$bundle/Contents/Resources/"
exe="$bundle/Contents/MacOS/Chimebar"
install -m 755 "$bin" "$exe"
# SwiftPM's development rpaths point into the checkout and the build toolchain.
rpaths=()
while read -r path; do
  case "$path" in
    /usr/lib/swift|@executable_path/../Frameworks) ;;
    *) rpaths+=(-delete_rpath "$path") ;;
  esac
done < <(otool -l -arch arm64 "$exe" | awk '/cmd LC_RPATH/{getline;getline;sub(/^ *path /,"");sub(/ \(offset .*$/,"");print}')
install_name_tool "${rpaths[@]}" -add_rpath '@executable_path/../Frameworks' "$exe"
framework="$bundle/Contents/Frameworks/Sparkle.framework"
ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework"
cp "$sparkle/LICENSE" "$bundle/Contents/Resources/Sparkle-LICENSE.txt"
info="$bundle/Contents/Info.plist"
cp Resources/Info.plist "$info"
case "${AGENTPULSE_CHANNEL:-beta}" in
  beta) ;;
  production) plutil -insert AgentPulseProduction -bool YES "$info" ;;
  *) echo "Unknown cloud channel" >&2; exit 1 ;;
esac
if [[ -n "$feed" ]]; then
  key="${AGENTPULSE_PUBLIC_UPDATE_KEY:?Supply the public Sparkle key for the configured feed}"
  [[ "$key" =~ ^[a-zA-Z0-9+/]{43}=$ ]] || { echo "Missing Sparkle public key" >&2; exit 1; }
  plutil -insert SUPublicEDKey -string "$key" "$info"
  plutil -insert SUFeedURL -string "$feed" "$info"
  plutil -insert SURequireSignedFeed -bool YES "$info"
  plutil -insert SUEnableAutomaticChecks -bool YES "$info"
  plutil -insert SUAllowsAutomaticUpdates -bool NO "$info"
fi
AGENTPULSE_BUNDLE="$bundle/Contents/Resources" ./scripts/package-collector.sh
sign=(codesign --force --sign "$identity")
if [[ "$identity" != - ]]; then
  sign+=(--timestamp --options runtime)
  helpers="$framework/Versions/B"
  for part in "$helpers"/XPCServices/*.xpc "$helpers/Autoupdate" "$helpers/Updater.app" "$framework"; do
    "${sign[@]}" "$part"
  done
fi
"${sign[@]}" "$bundle"
codesign --verify --deep --strict "$bundle"
for binary in "$exe" "$framework/Sparkle"; do
  archs=" $(lipo -archs "$binary") "
  [[ "$archs" == *" arm64 "* && "$archs" == *" x86_64 "* ]] || { echo "Missing universal slice in $binary" >&2; exit 1; }
done
ditto -c -k --sequesterRsrc --keepParent "$bundle" "$work/Chimebar-macOS.zip"
if [[ -e "$app" ]]; then mv "$app" "$work/previous.app"; fi
mv "$bundle" "$app"
mv "$work/Chimebar-macOS.zip" "$out/"
echo "Built $app"
