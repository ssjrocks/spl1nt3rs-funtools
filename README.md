# spl1nt3rs funtools

Fun tools for [DrainSim](https://store.steampowered.com/app/2963800/): open fire hydrants and flood the street,
lay fire hoses, set up your own hydrants, and drive a water truck. They work like the game's own tools:
bought in the shop, loaded into the van, picked up with E. No extra keys.

![A fire hose from a hydrant flooding the street](docs/hydrant-open.jpg)

## Install

### Windows

1. Download **[spl1nt3rs-funtools.zip](https://github.com/ssjrocks/spl1nt3rs-funtools/releases/latest/download/spl1nt3rs-funtools.zip)**.
2. In Steam, right-click DrainSim > Manage > **Browse local files**. A folder opens with `DrainSim.exe` in it.
3. Right-click the zip > **Extract All...** > **Browse...**, pick that folder, then **Extract**.
   (Or open the zip and drag its `DrainSim` folder into that folder.)
4. Start the game. That's it.

If Windows asks to replace files, you already have UE4SS from another mod: skip those files.

To remove it: delete `DrainSim\Binaries\Win64\ue4ss\Mods\Hydrants` and
`DrainSim\Content\Paks\LogicMods\HydrantTools.pak` in the game folder (and `DrainSim\Binaries\Win64\dwmapi.dll`
and the `ue4ss` folder next to it, if no other mod uses them).

### Linux and Steam Deck

Open a terminal (Steam Deck: Desktop Mode, then Konsole), paste this and press Enter:

```bash
curl -fsSL https://github.com/ssjrocks/spl1nt3rs-funtools/releases/latest/download/install-linux.sh | bash
```

It finds DrainSim in your Steam libraries (normal, Flatpak or snap Steam), puts the files in and sets Proton
up to load the mod, so no launch options are needed. If you've never started DrainSim, start it once first,
quit, and run the command again. To remove it, run the same command with `-s -- --uninstall` after `bash`.

Or extract the zip as on Windows and set DrainSim's launch options in Steam (right-click > Properties >
General) to `WINEDLLOVERRIDES="dwmapi=n,b" %command%`.

## What's in it

**Fire hydrants.** Take the wrench to any fire hydrant in a level and press E: hold the left mouse button and
move right to open it, left to close it. The prompt shows how far it's open, in whole percent, and it stays
that way when you let go. Fully open, a hydrant lets out as much water as the water truck empties.

![Opening a fire hydrant with the wrench](docs/hydrant-wrench.jpg)

**Fire hose** (shop). 90 m of hose. Carry the coil to a hydrant or the back of the water truck and left-click
to attach it. Like the pump hose, it finds its own way to where you look (green: it can go there, red: too
far or no ground); left-click puts the nozzle down. The water comes out at the hose end. Tap E at the hose end
to carry it somewhere else, hold E to roll the hose up again.

![Laying the fire hose from the water truck: the green line is where it will go](docs/fire-hose.jpg)

![A fire hose laid from a hydrant](docs/hose-from-hydrant.jpg)

**Fire hydrant** (shop). Carry it and left-click the ground to set it up; open it with the wrench like any
hydrant. Hold E at it with empty hands to take it down.

**Water truck.** Parked next to your van at the start of a mission. Its two valve wheels pump water in
through the fire hose or empty the tank out of it; its pump is one and a half times as strong as the red
pump. The sight glass between the wheels shows how full the tank is.

![The water truck parked next to the van](docs/water-truck.jpg)

![The valve wheels and the sight glass on the back of the tank](docs/truck-valves.jpg)

![The water truck emptying its tank through the fire hose](docs/truck-emptying.jpg)

Look at the driver's door and press E to drive it with the normal movement keys; E gets you out. The
wheels roll as it goes and the front ones steer. While you drive, the camera is behind the truck (the mouse
turns it round the truck). The truck climbs kerbs, sandbag walls and steps up to about 1 m; anything higher
stops it.

![Driving the water truck over a sandbag wall](docs/truck-climbing.jpg)

Buy the hose and the hydrant in the whiteboard shop, then load them into the van in Equipment Selection
like the game's tools. Carried, they show in the tool bar like the game's tools, and you can switch between
them with the mouse wheel.

![The tool bar: a fire hose coil, the wrench and a fire hydrant](docs/toolbar.png)

## Good to know

- The mod runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (MIT licence), included in the zip:
  `DrainSim\Binaries\Win64\dwmapi.dll` and the `ue4ss` folder.
- The mod itself is the `Hydrants` folder in `ue4ss\Mods`, and `HydrantTools.pak` (the shop and tool bar icons) in
  `DrainSim\Content\Paks\LogicMods`.
- Some antivirus programs distrust `dwmapi.dll` from UE4SS, because it loads code into the game. That's how
  UE4SS mods work.
- A DrainSim update can break the mod until it's updated here. Something wrong? Look at
  `DrainSim\Binaries\Win64\ue4ss\UE4SS.log` (lines with `[Hydrants]`) and open an issue with it.
- Steam's "Verify integrity of game files" doesn't remove the mod; delete it as above.

## Building a release

```bash
scripts/build-release.sh 1.2.0
```

Needs `zip`, `unzip` and `luac` (Ubuntu: `apt install zip unzip lua5.1`) and the UE4SS release zip in
`vendor/` (see the script). It writes the zip, the Linux script and `SHA256SUMS` into `build/`.

## Licence

spl1nt3rs funtools is MIT licensed (see `LICENSE`). The zip also contains UE4SS, which has its own MIT
licence (`DrainSim\Binaries\Win64\ue4ss\LICENSE`). DrainSim belongs to its developers; this is a fan mod.
