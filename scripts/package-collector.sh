#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(node -p "require('./collector/package.json').version")
out="$PWD/dist/AgentPulse-Collector-$version.zip"
mkdir -p dist .build
stage=$(mktemp -d "$PWD/.build/collector.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/AgentPulse-Collector"
cp collector/{*.mjs,package.json,package-lock.json,README.md,agentpulse.service} "$stage/AgentPulse-Collector"
cd "$stage/AgentPulse-Collector"
npm ci --ignore-scripts --omit=dev --no-fund --no-audit
npm test
if [[ -n "${AGENTPULSE_BUNDLE:-}" ]]; then
  node "$OLDPWD/scripts/pack-vm.mjs" "$AGENTPULSE_BUNDLE"
fi
cd ..
zip -qr release.zip AgentPulse-Collector -x '*/.DS_Store'
mv release.zip "$out"
echo "Built $out"
