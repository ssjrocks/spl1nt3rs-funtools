#!/bin/bash
# Build a release: scripts/build-release.sh VERSION
# Makes, in build/: spl1nt3rs-funtools.zip (only a DrainSim folder: extracted into the game folder it's ready
# to go), install-linux.sh (Linux / Steam Deck) and SHA256SUMS. Needs zip, unzip and luac.
# UE4SS comes from vendor/ (not in git: the UE4SS experimental build v4.0.0-29-g235d248e release zip from
# https://github.com/UE4SS-RE/RE-UE4SS/releases), checked against its SHA-256 below.
set -euo pipefail
VERSION="${1:?usage: scripts/build-release.sh VERSION (e.g. 1.0.0)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UE4SS_ZIP="$ROOT/vendor/UE4SS_v4.0.0-29-g235d248e.zip"
UE4SS_SHA=3fe8533f85f4b07adf435b002bffe33ce884186365350d312859801879c492d8
OUT="$ROOT/build"; STAGE="$OUT/stage"

[ -f "$UE4SS_ZIP" ] || { echo "missing $UE4SS_ZIP" >&2; exit 1; }
echo "$UE4SS_SHA  $UE4SS_ZIP" | sha256sum -c --quiet || { echo "UE4SS zip checksum mismatch" >&2; exit 1; }
luac -p "$ROOT/mods/Hydrants/Scripts/main.lua"

rm -rf "$OUT"; mkdir -p "$STAGE"
W="$STAGE/DrainSim/Binaries/Win64"
mkdir -p "$W" "$STAGE/DrainSim/Content/Paks/LogicMods"
unzip -q "$UE4SS_ZIP" -d "$W"
mkdir -p "$W/ue4ss/Mods/Hydrants"
cp -r "$ROOT/mods/Hydrants/Scripts" "$ROOT/mods/Hydrants/enabled.txt" "$W/ue4ss/Mods/Hydrants/"
cp "$ROOT/paks/HydrantTools.pak" "$STAGE/DrainSim/Content/Paks/LogicMods/"
sed "s/@VERSION@/$VERSION/g" "$ROOT/installer/README.txt" > "$W/ue4ss/Mods/Hydrants/README.txt"

(cd "$STAGE" && zip -qr -X "$OUT/spl1nt3rs-funtools.zip" DrainSim)
cp "$ROOT/installer/install-linux.sh" "$OUT/"
(cd "$OUT" && sha256sum spl1nt3rs-funtools.zip install-linux.sh > SHA256SUMS)
ls -la "$OUT"
