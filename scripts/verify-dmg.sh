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
python3 - "$app/Contents/Resources" "$out" <<'PY'
import base64, gzip, json, sys, zipfile, plistlib
from pathlib import Path
resources, out = map(Path, sys.argv[1:])
src = Path("open-core") if Path("open-core/LICENSE").exists() else Path(".")
collector = json.loads(Path("collector/package.json").read_text())
with gzip.open(resources / "Collector.gz") as payload:
    files = json.load(payload)
if collector.get("license") != "Apache-2.0" or not (resources / "Sparkle-LICENSE.txt").stat().st_size:
    raise SystemExit("Missing package license")
with zipfile.ZipFile(out / f"AgentPulse-Collector-{collector['version']}.zip") as archive:
    production = plistlib.loads((resources.parent / "Info.plist").read_bytes()).get("AgentPulseProduction", False)
    host = "agentpulse-production" if production else "agentpulse-accounts"
    account = archive.read("AgentPulse-Collector/account.mjs")
    if account != base64.b64decode(files["account.mjs"]) or f"export const origin = 'https://{host}.nozma-knows.workers.dev'".encode() not in account:
        raise SystemExit("Collector and Mac account channels differ")
    for name, expected in [("LICENSE", (src / "LICENSE").read_bytes()),
                           ("NOTICE", (src / "NOTICE").read_bytes()),
                           ("node_modules/ws/LICENSE", (resources / "ws-LICENSE.txt").read_bytes())]:
        if not expected or archive.read("AgentPulse-Collector/" + name) != expected or base64.b64decode(files[name]) != expected:
            raise SystemExit("Collector license mismatch: " + name)
        if "/" not in name and (resources / f"AgentPulse-{name}.txt").read_bytes() != expected:
            raise SystemExit("Mac license mismatch: " + name)
print("Verified licenses in the app, embedded collector and standalone ZIP")
PY
"$app/Contents/MacOS/AgentPulse" --demo --smoke-test
