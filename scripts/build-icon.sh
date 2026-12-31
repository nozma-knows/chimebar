#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/AgentPulse.iconset"
swiftc -parse-as-library Sources/AgentPulse/Brand.swift scripts/icon.swift -o "$work/icon"
"$work/icon" "$work/AgentPulse.iconset"
iconutil -c icns "$work/AgentPulse.iconset" -o "$1"
