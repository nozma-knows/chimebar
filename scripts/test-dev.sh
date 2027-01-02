#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Exercise the same Dev executable in an entirely disposable preferences domain.
qa="$PWD/.build/dev-ui"
app="$qa/Chimebar QA.app"
mkdir -p "$qa"
if [[ "${1:-}" == --with-t3 ]]; then
  touch "$qa/test-t3"
  trap 'rm -f "$qa/test-t3"' EXIT
else
  rm -f "$qa/test-t3"
fi
if [[ -e "$app" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == local.chimebar.dev.qa ]]
  rm -rf "$app"
fi
ditto "dist/dev/Chimebar Dev.app" "$app"
plutil -replace CFBundleIdentifier -string local.chimebar.dev.qa "$app/Contents/Info.plist"
codesign --force --sign - "$app"
xcodebuild test -project Tests/DevUI/ChimebarDev.xcodeproj -scheme ChimebarDevUI \
  -destination 'platform=macOS,arch='$(uname -m) -derivedDataPath "$qa/build" -parallel-testing-enabled NO
