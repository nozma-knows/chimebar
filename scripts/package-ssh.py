#!/usr/bin/env python3
"""Build a self-contained SSH installer for a previously paired Linux workspace."""
import argparse
import base64
import hashlib
import io
import json
from pathlib import Path
import re
import tarfile
import zipfile

parser = argparse.ArgumentParser()
parser.add_argument("host", help="SSH alias for the paired Linux workspace")
parser.add_argument("--autostart", action="store_true", help="Enable Coder startup and Bash fallback on install")
args = parser.parse_args()
if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,252}", args.host):
    parser.error("Expected a hostname or SSH alias")
root = Path(__file__).resolve().parents[1]
version = json.loads((root / "collector/package.json").read_text())["version"]
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    parser.error("Invalid collector version")
archive = root / "dist" / f"AgentPulse-Collector-{version}.zip"
data = io.BytesIO()
with zipfile.ZipFile(archive) as src, tarfile.open(mode="w:gz", fileobj=data, format=tarfile.GNU_FORMAT) as tar:
    for item in src.infolist():
        if item.is_dir():
            continue
        folder, _, name = item.filename.partition("/")
        if folder != "AgentPulse-Collector" or not name or name.startswith("/") or ".." in name.split("/"):
            raise ValueError("Unexpected archive layout")
        info = tarfile.TarInfo(name)
        info.size = item.file_size
        info.mode = 0o600
        tar.addfile(info, io.BytesIO(src.read(item)))
payload = data.getvalue()

script = r"""#!/bin/bash
# AgentPulse Linux collector. Reuses this VM user's pairing. No sudo. Startup mode: @@MODE@@.
set -euo pipefail
target=@@HOST@@
folder=AgentPulse-Collector-@@VERSION@@
control() {
  ssh -t "$target" "bash -ic 'cd ~/$folder && exec node agentpulse.mjs $1'"
}
case "${1:-install}" in
  stop|status|enable|disable) control "$1"; exit ;;
  start|install) ;;
  *) echo "Usage: bash $0 [start|status|stop|enable|disable]" >&2; exit 2 ;;
esac

if [[ "${1:-install}" == install ]]; then
  echo "Installing AgentPulse @@VERSION@@ on ${target}…"
  ssh -T "$target" 'set -eu
umask 077
cd "$HOME"
test -r "$HOME/.agentpulse/collector.json" || { echo "Sign in to AgentPulse on this VM first."; exit 1; }
dest="$HOME/AgentPulse-Collector-@@VERSION@@"
stage=$(mktemp -d "$HOME/.agentpulse-transfer.XXXXXXXX")
cleanup() { rm -rf "$stage"; }
trap cleanup EXIT
cd "$stage"
base64 -d > collector.tar.gz
echo "@@HASH@@  collector.tar.gz" | sha256sum -c -
mkdir release
tar -xzf collector.tar.gz -C release
if [ -e "$dest" ] || [ -L "$dest" ]; then
  if [ -L "$dest" ] || ! diff -qr release "$dest" >/dev/null; then
    echo "Existing destination differs. No files replaced." >&2
    exit 1
  fi
else
  mv -n release "$dest"
fi
echo "Reusing existing pairing."
' <<'PAYLOAD'
@@DATA@@PAYLOAD
fi

if [[ "${1:-install}" == install && "@@MODE@@" == autostart ]]; then
  control enable
else
  control background
fi
echo "Launcher disconnected. Checking the background collector over a new SSH session…"
sleep 2
control status
echo "You can close Terminal. To check again, run this script with status."
"""
mode = "autostart" if args.autostart else "background"
out = archive.parent / f"AgentPulse-{args.host.removesuffix('.coder')}-{mode}.sh"
out.write_text(script.replace("@@MODE@@", mode).replace("@@HOST@@", args.host).replace("@@VERSION@@", version)
               .replace("@@HASH@@", hashlib.sha256(payload).hexdigest())
               .replace("@@DATA@@", base64.encodebytes(payload).decode()))
print(out)
