#!/bin/bash
# spl1nt3rs funtools: installer for Linux and Steam Deck (DrainSim under Proton).
#
#   curl -fsSL https://github.com/ssjrocks/spl1nt3rs-funtools/releases/latest/download/install-linux.sh | bash
#
# Finds DrainSim in your Steam libraries (normal, Flatpak or snap Steam), puts in UE4SS (the mod loader,
# only when there's none yet or funtools put it there before) and the mods, and tells Proton to load
# UE4SS (a DLL override in the game's own Wine prefix, so no launch options are needed).
#   --uninstall          take out what funtools put in
#   --game DIR           the DrainSim folder (the one with DrainSim.exe), if it isn't found by itself
#   --from DIR           use files from an unpacked release zip instead of downloading it
set -euo pipefail

REPO="ssjrocks/spl1nt3rs-funtools"
APPID=2963800
EXE="DrainSim-Win64-Shipping.exe"
UNINSTALL=0 GAME="" FROM=""
while [ $# -gt 0 ]; do
    case "$1" in
        --uninstall) UNINSTALL=1 ;;
        --game) GAME="${2:?--game needs a folder}"; shift ;;
        --from) FROM="${2:?--from needs a folder}"; shift ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
die() { echo; echo "ERROR: $*" >&2; exit 1; }

# --- find the game ----------------------------------------------------------------------------------
LIB=""
if [ -z "$GAME" ]; then
    libs=()
    for r in "$HOME/.local/share/Steam" "$HOME/.steam/steam" "$HOME/.steam/root" \
             "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam" "$HOME/snap/steam/common/.local/share/Steam"; do
        vdf="$r/steamapps/libraryfolders.vdf"
        [ -f "$vdf" ] || continue
        libs+=("$r")
        while IFS= read -r p; do libs+=("$p"); done < <(sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' "$vdf")
    done
    for l in "${libs[@]}"; do
        if [ -f "$l/steamapps/appmanifest_$APPID.acf" ] && [ -f "$l/steamapps/common/DrainSim/DrainSim/Binaries/Win64/$EXE" ]; then
            GAME="$l/steamapps/common/DrainSim"; LIB="$l/steamapps"; break
        fi
    done
    [ -n "$GAME" ] || die "DrainSim wasn't found in your Steam libraries. Run this again with --game and the DrainSim folder (Steam: right-click DrainSim > Manage > Browse local files)."
else
    [ -f "$GAME/DrainSim/Binaries/Win64/$EXE" ] || die "$GAME isn't the DrainSim folder (no DrainSim/Binaries/Win64/$EXE in it)."
    LIB="$(cd "$GAME/../.." && pwd)"
fi
W="$GAME/DrainSim/Binaries/Win64"
PAKS="$GAME/DrainSim/Content/Paks/LogicMods"
REG="$LIB/compatdata/$APPID/pfx/user.reg"
MARK="$W/ue4ss/.installed-by-funtools"
echo "DrainSim: $GAME"

# Wine names the process after its exe (cut to 15 characters); pgrep -f would also match any shell whose
# command line merely mentions the name.
if pgrep "^DrainSim-Win64" >/dev/null 2>&1; then die "DrainSim is running. Quit the game, then run this again."; fi

# --- uninstall --------------------------------------------------------------------------------------
if [ "$UNINSTALL" = 1 ]; then
    rm -rf "$W/ue4ss/Mods/Hydrants"
    rm -f "$PAKS/HydrantTools.pak"; rmdir "$PAKS" 2>/dev/null || true
    if [ -f "$MARK" ]; then
        rm -f "$W/dwmapi.dll" "$W/ue4ss/UE4SS.dll" "$W/ue4ss/UE4SS-settings.ini" "$W/ue4ss/LICENSE" "$W/ue4ss/"*.log "$MARK"
        rm -rf "$W/ue4ss/UE4SS_SDK_Backends"
        for m in BPML_GenericFunctions BPModLoaderMod CheatManagerEnablerMod ConsoleCommandsMod ConsoleEnablerMod \
                 Keybinds LineTraceMod SplitScreenMod shared mods.txt; do rm -rf "$W/ue4ss/Mods/$m"; done
        rmdir "$W/ue4ss/Mods" "$W/ue4ss" 2>/dev/null || true
        echo "Removed UE4SS (funtools had put it there). The DLL override in the game's Wine prefix stays: it does nothing without UE4SS."
    fi
    echo "spl1nt3rs funtools is uninstalled."
    exit 0
fi

# --- the files --------------------------------------------------------------------------------------
TMP=""
cleanup() { if [ -n "$TMP" ]; then rm -rf "$TMP"; fi; }
trap cleanup EXIT
if [ -z "$FROM" ]; then
    here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
    if [ -n "$here" ] && [ -d "$here/DrainSim/Binaries/Win64/ue4ss" ]; then
        FROM="$here"                                   # run from an unpacked release zip
    else
        TMP="$(mktemp -d)"
        url="https://github.com/$REPO/releases/latest/download/spl1nt3rs-funtools.zip"
        echo "Downloading $url"
        if command -v curl >/dev/null; then curl -fsSL "$url" -o "$TMP/f.zip"; else wget -qO "$TMP/f.zip" "$url"; fi
        if command -v unzip >/dev/null; then unzip -q "$TMP/f.zip" -d "$TMP/x"
        else python3 -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$TMP/f.zip" "$TMP/x"; fi
        FROM="$TMP/x"
    fi
fi
S="$FROM/DrainSim/Binaries/Win64"
[ -f "$S/ue4ss/Mods/Hydrants/Scripts/main.lua" ] || die "the release files are incomplete ($FROM)."

if [ -f "$MARK" ] || [ ! -f "$W/ue4ss/UE4SS.dll" ]; then
    echo "Installing UE4SS (the mod loader)"
    mkdir -p "$W/ue4ss"
    cp -f "$S/dwmapi.dll" "$W/"
    (cd "$S/ue4ss" && find . -path ./Mods/Hydrants -prune -o -type f -print0) | while IFS= read -r -d '' f; do
        mkdir -p "$W/ue4ss/$(dirname "$f")"; cp -f "$S/ue4ss/$f" "$W/ue4ss/$f"
    done
    touch "$MARK"
else
    echo "UE4SS is already installed: kept as it is"
fi
echo "Installing the funtools mods"
rm -rf "$W/ue4ss/Mods/Hydrants/Scripts"
mkdir -p "$W/ue4ss/Mods/Hydrants" "$PAKS"
cp -rf "$S/ue4ss/Mods/Hydrants/." "$W/ue4ss/Mods/Hydrants/"
cp -f "$FROM/DrainSim/Content/Paks/LogicMods/HydrantTools.pak" "$PAKS/"

# --- Proton has to load UE4SS's dwmapi.dll ----------------------------------------------------------
KEY='[Software\\Wine\\AppDefaults\\DrainSim-Win64-Shipping.exe\\DllOverrides]'   # as Wine writes it
if [ -f "$REG" ]; then
    if grep -A3 -F "$KEY" "$REG" | grep -q '"dwmapi"="native,builtin"'; then
        echo "Proton is already set to load UE4SS"
    else
        cp -p "$REG" "$REG.before-funtools"
        printf '\n%s %s\n#time=%x\n"dwmapi"="native,builtin"\n' "$KEY" "$(date +%s)" "$(( ($(date +%s) + 11644473600) * 10000000 ))" >> "$REG"
        echo "Proton set to load UE4SS (backup: $REG.before-funtools)"
    fi
    echo
    echo "Done. Start DrainSim from Steam as usual."
else
    echo
    echo "Done, one more step: DrainSim hasn't been started under Proton yet, so its Wine prefix doesn't exist."
    echo "Either start the game once, quit it and run this installer again, or in Steam set DrainSim's"
    echo "launch options (right-click > Properties > General) to:  WINEDLLOVERRIDES=\"dwmapi=n,b\" %command%"
fi
echo "To remove it later: the same command with --uninstall at the end (... | bash -s -- --uninstall)."
