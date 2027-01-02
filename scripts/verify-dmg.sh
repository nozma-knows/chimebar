#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${AGENTPULSE_DIST_DIR:-$PWD/dist}"
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
dmg="$out/Chimebar-$version.dmg"
mount="$(mktemp -d)"
cleanup() {
  if [[ -d "$mount/Chimebar.app" ]]; then hdiutil detach "$mount"; fi
  rmdir "$mount"
}
trap cleanup EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg" >/dev/null
[[ "$(readlink "$mount/Applications")" == /Applications ]]
[[ -f "$mount/.DS_Store" && -f "$mount/.background.tiff" ]]
# Check the packaged Finder view, including the space taken by the title bar.
".build/dmg-tools/bin/python" - "$mount" "$version" <<'PY'
import plistlib, re, subprocess, sys
from pathlib import Path
from ds_store import DSStore
from mac_alias import (Alias, kBookmarkCNIDPath, kBookmarkPath, kBookmarkVolumeName,
                       kBookmarkVolumePath, kBookmarkVolumeURL, kBookmarkVolumeUUID)

root = Path(sys.argv[1])
with DSStore.open(str(root / ".DS_Store"), "r") as store:
    view = store["."]["bwsp"]
    x, y, w, h = map(int, re.findall(r"-?\d+", view["WindowBounds"]))
    left = store["Chimebar.app"]["Iloc"]
    right = store["Applications"]["Iloc"]
    icons = store["."]["icvp"]
    bookmark = store["."]["pBBk"]
# Finder uses both a legacy alias and a file bookmark. A TIFF can exist
# on the disk even if these point to another copy mounted during the build.
alias = Alias.from_bytes(icons["backgroundImageAlias"])
info = plistlib.loads(subprocess.check_output(["diskutil", "info", "-plist", str(root)]))
name = info["VolumeName"]
volume = Path("/Volumes") / name
art = root / ".background.tiff"
if (icons["backgroundType"] != 2 or alias.volume.name != name
        or alias.volume.posix_path != str(volume) or alias.target.folder_name != name
        or alias.target.filename != art.name or alias.target.cnid != art.stat().st_ino
        or bookmark[kBookmarkVolumeName] != name or bookmark[kBookmarkVolumePath] != str(volume)
        or bookmark[kBookmarkVolumeURL].absolute != volume.as_uri()
        or bookmark[kBookmarkVolumeUUID].upper() != info["VolumeUUID"].upper()
        or bookmark[kBookmarkPath] != [art.name] or bookmark[kBookmarkCNIDPath] != [art.stat().st_ino]):
    raise SystemExit("Finder background references do not match this installer volume")
if name != "Chimebar-" + sys.argv[2]:
    raise SystemExit("Installer volume must identify the app version")
image = subprocess.check_output(["sips", "-g", "pixelWidth", "-g", "pixelHeight",
                                 str(root / ".background.tiff")], text=True)
width, height = map(int, re.findall(r"pixel(?:Width|Height): (\d+)", image))
if w != width or h < height + 32 or view["ShowToolbar"] or view["ShowStatusBar"]:
    raise SystemExit("Installer window clips the background or instructions")
if (left[0] >= right[0] or left[0] + right[0] != width or left[1] != right[1]
        or left[1] - icons["iconSize"] / 2 < 106
        or left[1] + icons["iconSize"] / 2 + 2 * icons["textSize"] > 276):
    raise SystemExit("Installer icons are misaligned or overlap instructions")
print("Verified Finder background references, window bounds and icon placement")
PY
app="$mount/Chimebar.app"
codesign --verify --deep --strict "$app"
for sound in ChimebarChime.wav ChimebarBloom.wav; do
  cmp "Resources/Sounds/$sound" "$app/Contents/Resources/$sound"
  afinfo "$app/Contents/Resources/$sound" >/dev/null
done
cmp "$app/Contents/Info.plist" "$out/Chimebar.app/Contents/Info.plist"
cmp "$app/Contents/MacOS/Chimebar" "$out/Chimebar.app/Contents/MacOS/Chimebar"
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
info = plistlib.loads((resources.parent / "Info.plist").read_bytes())
if info["CFBundleIdentifier"] != "local.agentpulse.monitor":
    raise SystemExit("The bundle ID must preserve existing preferences and updates")
if any(info[k] != "Chimebar" for k in ("CFBundleExecutable", "CFBundleName", "CFBundleDisplayName")):
    raise SystemExit("Unexpected app identity")
if not (resources / info["CFBundleIconFile"]).is_file():
    raise SystemExit("Missing app icon")
with zipfile.ZipFile(out / f"Chimebar-Collector-{collector['version']}.zip") as archive:
    production = info.get("AgentPulseProduction", False)
    host = "agentpulse-production" if production else "agentpulse-accounts"
    if archive.read("Chimebar-Collector/hooks.mjs") != (resources / "hooks.mjs").read_bytes():
        raise SystemExit("Mac and collector integration helpers differ")
    for entry in ("agentpulse.mjs", "chimebar.mjs", "hooks.mjs"):
        if archive.read("Chimebar-Collector/" + entry) != base64.b64decode(files[entry]):
            raise SystemExit("Embedded and standalone collector entry points differ")
    account = archive.read("Chimebar-Collector/account.mjs")
    if account != base64.b64decode(files["account.mjs"]) or f"export const origin = 'https://{host}.nozma-knows.workers.dev'".encode() not in account:
        raise SystemExit("Collector and Mac account channels differ")
    for name, expected in [("LICENSE", (src / "LICENSE").read_bytes()),
                           ("NOTICE", (src / "NOTICE").read_bytes()),
                           ("node_modules/ws/LICENSE", (resources / "ws-LICENSE.txt").read_bytes())]:
        if not expected or archive.read("Chimebar-Collector/" + name) != expected or base64.b64decode(files[name]) != expected:
            raise SystemExit("Collector license mismatch: " + name)
        if "/" not in name and (resources / f"Chimebar-{name}.txt").read_bytes() != expected:
            raise SystemExit("Mac license mismatch: " + name)
print("Verified licenses in the app, embedded collector and standalone ZIP")
PY
"$app/Contents/MacOS/Chimebar" --demo --smoke-test
