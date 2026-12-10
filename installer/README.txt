spl1nt3rs funtools @VERSION@ for DrainSim
==========================================
https://github.com/ssjrocks/spl1nt3rs-funtools

Installing (Windows)
  1. In Steam, right-click DrainSim > Manage > Browse local files. A folder opens with DrainSim.exe in it.
  2. Right-click spl1nt3rs-funtools.zip > Extract All... > Browse..., pick that folder, then Extract.
     (Or open the zip and drag its DrainSim folder into that folder.)
  3. Start the game. That's it.
  If Windows asks to replace files, you already have UE4SS from another mod: choose to skip those files.

Linux / Steam Deck: do the same, then in Steam set DrainSim's launch options (right-click > Properties >
General) to:   WINEDLLOVERRIDES="dwmapi=n,b" %command%
Or use install-linux.sh from the GitHub page, which does all of it.

What goes where (inside the game folder)
  DrainSim\Binaries\Win64\dwmapi.dll and ue4ss\     UE4SS, the mod loader (MIT licence: ue4ss\LICENSE)
  DrainSim\Binaries\Win64\ue4ss\Mods\Hydrants\      the funtools mod (this file is in it)
  DrainSim\Content\Paks\LogicMods\HydrantTools.pak  its shop icons

Removing it
  Delete DrainSim\Binaries\Win64\ue4ss\Mods\Hydrants and DrainSim\Content\Paks\LogicMods\HydrantTools.pak.
  To remove UE4SS too (if no other mod uses it): delete DrainSim\Binaries\Win64\dwmapi.dll and the ue4ss folder.
  Steam's "Verify integrity of game files" does NOT remove mods.

Something wrong? Look in DrainSim\Binaries\Win64\ue4ss\UE4SS.log for lines with [Hydrants] and open an
issue on the GitHub page with it.
