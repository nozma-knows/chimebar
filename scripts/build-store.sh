#!/bin/bash
# Build a separate Mac App Store app. No upload or release on this path.
set -euo pipefail
cd "$(dirname "$0")/.."
kind="${1:---local}"
case "$kind" in --local|--distribution) ;; *) echo "Use --local or --distribution" >&2; exit 2;; esac
bundle=com.chimebar.mac
out="${CHIMEBAR_STORE_OUT:-$PWD/dist/store-${kind#--}}"
mkdir -p "$out" .build
work="$(mktemp -d "$PWD/.build/store-package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
app="$work/Chimebar.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
export CHIMEBAR_STORE=1
options=(--scratch-path .build/mas -c release --arch arm64 --arch x86_64)
swift build "${options[@]}" --product Chimebar
bin="$(swift build "${options[@]}" --show-bin-path)/Chimebar"
install -m 755 "$bin" "$app/Contents/MacOS/Chimebar"
./scripts/build-icon.sh "$app/Contents/Resources/Chimebar.icns"
install -m 644 Resources/Sounds/*.wav "$app/Contents/Resources/"
info="$app/Contents/Info.plist"
cp Resources/Info.plist "$info"
plutil -replace CFBundleIdentifier -string "$bundle" "$info"
if plutil -extract AgentPulsePrerelease raw "$info" >/dev/null 2>&1; then
    plutil -remove AgentPulsePrerelease "$info"
fi
plutil -insert AgentPulseProduction -bool YES "$info"
plutil -insert LSApplicationCategoryType -string public.app-category.developer-tools "$info"
plutil -insert NSHumanReadableCopyright -string "Copyright © 2027 Milbo LLC" "$info"
plutil -insert CFBundleSupportedPlatforms -json '["MacOSX"]' "$info"
plutil -insert DTPlatformName -string macosx "$info"
plutil -insert DTSDKName -string "macosx$(xcrun --sdk macosx --show-sdk-version)" "$info"
plutil -insert DTSDKBuild -string "$(xcrun --sdk macosx --show-sdk-build-version)" "$info"
plutil -insert DTXcodeBuild -string "$(xcodebuild -version|awk '/Build version/ {print $3}')" "$info"
plutil -insert DTXcode -string "$(xcodebuild -version|awk '/Xcode/ {split($2,v,"."); printf "%02d%d%d",v[1],v[2],v[3]}')" "$info"
ent="$work/entitlements.plist"
cp distribution/Chimebar.entitlements "$ent"
identity=-
if [[ "$kind" = --distribution ]]; then
    profile="${CHIMEBAR_PROFILE:-$HOME/Library/Developer/ChimebarSigning/Chimebar.provisionprofile}"
    security cms -D -i "$profile" > "$work/profile.plist"
    team=$(plutil -extract TeamIdentifier.0 raw "$work/profile.plist")
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$work/profile.plist")" == "$team.$bundle" ]]
    install -m 644 "$profile" "$app/Contents/embedded.provisionprofile"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $team.$bundle" "$ent"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $team" "$ent"
    identity="${CHIMEBAR_STORE_IDENTITY:-$(security find-identity -v -p codesigning|awk -v t="$team" '/3rd Party Mac Developer Application|Apple Distribution/ && index($0,t) {print $2;exit}')}"
    installer="${CHIMEBAR_INSTALLER_IDENTITY:-$(security find-identity -v|awk -v t="$team" '/3rd Party Mac Developer Installer|Mac Installer Distribution/ && index($0,t) {print $2;exit}')}"
    [[ -n "$identity" && -n "$installer" ]] || { echo "Missing distribution identities" >&2;exit 1; }
fi
codesign --force -s "$identity" --options runtime --entitlements "$ent" "$app"
codesign --verify --strict --deep "$app"
codesign -d --entitlements - "$app" 2>/dev/null |grep -q 'com.apple.security.app-sandbox'
if otool -L "$app/Contents/MacOS/Chimebar"|grep -q Sparkle; then exit 1; fi
if [[ "$kind" = --distribution ]]; then
    productbuild --component "$app" /Applications --sign "$installer" "$work/Chimebar.pkg"
    pkgutil --check-signature "$work/Chimebar.pkg"
    mv "$work/Chimebar.pkg" "$out/"
fi
if [[ -e "$out/Chimebar.app" ]]; then mv "$out/Chimebar.app" "$work/old.app"; fi
mv "$app" "$out/"
echo "Built $out/Chimebar.app"
