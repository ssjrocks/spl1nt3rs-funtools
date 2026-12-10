# spl1nt3rs funtools

Fun tools for [DrainSim](https://store.steampowered.com/app/2963800/): open fire hydrants and flood the street,
lay fire hoses, set up your own hydrants, and drive a water truck. They work like the game's own tools:
bought in the shop, loaded into the van, picked up with E. No extra keys.

## Install

### Windows

1. Download **[spl1nt3rs-funtools-setup.exe](https://github.com/ssjrocks/spl1nt3rs-funtools/releases/latest/download/spl1nt3rs-funtools-setup.exe)** and open it.
2. Windows may say "Windows protected your PC" (the installer isn't signed): click **More info**, then
   **Run anyway**. Click **Yes** when Windows asks to allow changes.
3. That's it. The installer finds DrainSim through Steam by itself and offers to start the game.

To remove it: Windows Settings > Apps > **spl1nt3rs funtools** > Uninstall.

### Linux and Steam Deck

Open a terminal (Steam Deck: Desktop Mode, then Konsole), paste this and press Enter:

```bash
curl -fsSL https://github.com/ssjrocks/spl1nt3rs-funtools/releases/latest/download/install-linux.sh | bash
```

It finds DrainSim in your Steam libraries (normal, Flatpak or snap Steam) and sets Proton up to load the mod,
so no launch options are needed. If you've never started DrainSim, start it once first, quit, and run the
command again. To remove it, run the same command with `-s -- --uninstall` after `bash`.

### By hand

Download [spl1nt3rs-funtools.zip](https://github.com/ssjrocks/spl1nt3rs-funtools/releases/latest/download/spl1nt3rs-funtools.zip)
and follow `INSTALL.txt` inside: copy its `DrainSim` folder into the game's folder (Steam: right-click
DrainSim > Manage > Browse local files).

## What's in it

**Fire hydrants.** Take the wrench to any fire hydrant in a level and press E: hold the left mouse button and
move right to open it, left to close it. The more it's open, the more water comes out.

**Fire hose** (shop). Carry the coil to a hydrant or the back of the water truck and left-click to attach it.
Like the pump hose, it finds its own way to where you look (green: it can go there, red: too far or no
ground); left-click puts the nozzle down. Tap E at the hose end to carry it somewhere else, hold E to roll the
hose up again.

**Fire hydrant** (shop). Carry it and left-click the ground to set it up; open it with the wrench like any
hydrant. Hold E at it with empty hands to take it down.

**Water truck.** Parked next to your van at the start of a mission. Its two valve wheels pump water in
through the fire hose or empty the tank out of it. Look at the driver's door and press E to drive it with the
normal movement keys; E gets you out.

Buy the hose and the hydrant in the whiteboard shop, then load them into the van in Equipment Selection
like the game's tools.

## Good to know

- The mod runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (MIT licence), which the installers put in
  `DrainSim\Binaries\Win64` (`dwmapi.dll` and the `ue4ss` folder). If you already have UE4SS for another mod,
  it's kept as it is, and uninstalling funtools leaves it there.
- The mod itself is the `Hydrants` folder in `ue4ss\Mods`, and `HydrantTools.pak` (the shop icons) in
  `DrainSim\Content\Paks\LogicMods`.
- Some antivirus programs distrust `dwmapi.dll` from UE4SS, because it loads code into the game. That's how
  UE4SS mods work.
- A DrainSim update can break the mod until it's updated here. Something wrong? Look at
  `DrainSim\Binaries\Win64\ue4ss\UE4SS.log` (lines with `[Hydrants]`) and open an issue with it.
- Steam's "Verify integrity of game files" doesn't remove the mod; uninstall it as above.

## Building a release

```bash
scripts/build-release.sh 1.0.0
```

Needs `zip`, `unzip`, `luac` and `makensis` (Ubuntu: `apt install zip unzip lua5.1 nsis`) and the UE4SS
release zip in `vendor/` (see the script). It writes the zip, the Windows installer, the Linux script and
`SHA256SUMS` into `build/`.
