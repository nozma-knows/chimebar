#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(node -p "require('./collector/package.json').version")
out="${AGENTPULSE_DIST_DIR:-$PWD/dist}/AgentPulse-Collector-$version.zip"
mkdir -p "$(dirname "$out")" .build
stage=$(mktemp -d "$PWD/.build/collector.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/AgentPulse-Collector"
cp collector/{*.mjs,package.json,package-lock.json,README.md,agentpulse.service} "$stage/AgentPulse-Collector"
licenses=.
if [[ -f open-core/LICENSE ]]; then licenses=open-core; fi
cp "$licenses"/{LICENSE,NOTICE} "$stage/AgentPulse-Collector/"
cd "$stage/AgentPulse-Collector"
case "${AGENTPULSE_CHANNEL:-beta}" in
  beta) ;;
  production)
    # Select the fixed production origin only for new enrollments.
    node --input-type=module <<'JS'
import {readFileSync, writeFileSync} from 'node:fs'
const original = readFileSync('account.mjs', 'utf8')
const staged = original.replace(/^export const origin = .+$/m, "export const origin = 'https://agentpulse-production.nozma-knows.workers.dev'")
if (staged === original) throw Error('Missing collector origin')
writeFileSync('account.mjs', staged)
JS
    ;;
  *) echo "Unknown cloud channel" >&2; exit 1 ;;
esac
npm ci --ignore-scripts --omit=dev --no-fund --no-audit
npm test
if [[ -n "${AGENTPULSE_BUNDLE:-}" ]]; then
  cp LICENSE "$AGENTPULSE_BUNDLE/AgentPulse-LICENSE.txt"
  cp NOTICE "$AGENTPULSE_BUNDLE/AgentPulse-NOTICE.txt"
  cp node_modules/ws/LICENSE "$AGENTPULSE_BUNDLE/ws-LICENSE.txt"
  node "$OLDPWD/scripts/pack-vm.mjs" "$AGENTPULSE_BUNDLE"
fi
cd ..
zip -qr release.zip AgentPulse-Collector -x '*/.DS_Store'
mv release.zip "$out"
echo "Built $out"
