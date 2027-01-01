#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Chimebar.iconset"
swiftc -parse-as-library Sources/AgentPulse/Brand.swift scripts/icon.swift -o "$work/icon"
"$work/icon" "$work/Chimebar.iconset"
iconutil -c icns "$work/Chimebar.iconset" -o "$1"
