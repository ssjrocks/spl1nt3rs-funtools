; spl1nt3rs funtools: Windows installer (NSIS 3). Built by scripts/build-release.sh:
;   makensis -DVERSION=1.0.0 -DSTAGE=<staged files> -DOUTFILE=<exe> installer/funtools.nsi
;
; It finds DrainSim through Steam's own uninstall entry ("Steam App 2963800"), so a normal Steam install needs
; no clicks besides Windows' own prompts: the folder page only shows when the game isn't found. It puts in
; UE4SS (the mod loader) only when there's none yet, or when an earlier funtools put it there, and its
; uninstaller takes out only what funtools put in.

Unicode true
!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "x64.nsh"

!ifndef VERSION
  !error "pass -DVERSION=x.y.z"
!endif
!ifndef STAGE
  !error "pass -DSTAGE=<folder with DrainSim\...>"
!endif
!ifndef OUTFILE
  !define OUTFILE "spl1nt3rs-funtools-setup.exe"
!endif

!define NAME "spl1nt3rs funtools"
!define APPID 2963800
!define GAMEEXE "DrainSim\Binaries\Win64\DrainSim-Win64-Shipping.exe"
!define UNKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Spl1nt3rsFunTools"
!define UNEXE "spl1nt3rs-funtools-uninstall.exe"

Name "${NAME} ${VERSION}"
OutFile "${OUTFILE}"
RequestExecutionLevel admin          ; Steam's default library is under Program Files
SetCompressor /SOLID lzma
ShowInstDetails show
BrandingText "${NAME} ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${NAME}"
VIAddVersionKey "FileDescription" "${NAME} installer for DrainSim"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "spl1nt3r"

Var W   ; DrainSim\Binaries\Win64

!define MUI_PAGE_CUSTOMFUNCTION_PRE DirPre
!define MUI_DIRECTORYPAGE_TEXT_TOP "The installer couldn't find DrainSim by itself.$\r$\n$\r$\nPick the DrainSim folder: the one with DrainSim.exe in it. In Steam: right-click DrainSim, Manage, Browse local files, and copy the address from the top of that window."
!define MUI_DIRECTORYPAGE_TEXT_DESTINATION "DrainSim folder"
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_TITLE "${NAME} is installed"
!define MUI_FINISHPAGE_TEXT "Start DrainSim from Steam as usual: the fire hydrants, fire hose, water truck and hydrant tool are in the game.$\r$\n$\r$\nTo remove the mod: Windows Settings, Apps, ${NAME}, Uninstall."
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_TEXT "Start DrainSim now"
!define MUI_FINISHPAGE_RUN_FUNCTION StartGame
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
  ; Steam writes this entry for each installed game, whichever library it's in
  ReadRegStr $0 HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Steam App ${APPID}" "InstallLocation"
  ${If} $0 == ""
    SetRegView 32
    ReadRegStr $0 HKLM "Software\Microsoft\Windows\CurrentVersion\Uninstall\Steam App ${APPID}" "InstallLocation"
    ${If} ${RunningX64}
      SetRegView 64
    ${EndIf}
  ${EndIf}
  ${If} $0 == ""
    ReadRegStr $1 HKCU "Software\Valve\Steam" "SteamPath"
    ${If} $1 != ""
      StrCpy $0 "$1\steamapps\common\DrainSim"
    ${EndIf}
  ${EndIf}
  ${If} $0 == ""
    StrCpy $0 "$PROGRAMFILES32\Steam\steamapps\common\DrainSim"
  ${EndIf}
  StrCpy $INSTDIR $0
FunctionEnd

Function DirPre
  ${If} ${FileExists} "$INSTDIR\${GAMEEXE}"
    Abort   ; found: skip the folder page
  ${EndIf}
FunctionEnd

Function .onVerifyInstDir
  ${IfNot} ${FileExists} "$INSTDIR\${GAMEEXE}"
    Abort   ; keeps Install greyed out until the folder is DrainSim's
  ${EndIf}
FunctionEnd

Function StartGame
  ExecShell "open" "steam://rungameid/${APPID}"
FunctionEnd

!macro WaitForGameClosed ID
  ; Windows locks a running program's exe: if it can't be opened for writing, the game is running.
  ; (Nothing is written to it.)
  check_running_${ID}:
    ClearErrors
    FileOpen $0 "$INSTDIR\${GAMEEXE}" a
    ${If} ${Errors}
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "DrainSim is running. Close the game, then click Retry." /SD IDCANCEL IDRETRY check_running_${ID}
      Abort "DrainSim was running: nothing was changed."
    ${EndIf}
    FileClose $0
!macroend

Section "Install"
  !insertmacro WaitForGameClosed inst
  StrCpy $W "$INSTDIR\DrainSim\Binaries\Win64"

  ; UE4SS, the mod loader: put in when there's none, or when funtools put it there before (update)
  ReadRegDWORD $2 HKLM "${UNKEY}" "InstalledUE4SS"
  ${If} $2 == 1
  ${OrIfNot} ${FileExists} "$W\ue4ss\UE4SS.dll"
    DetailPrint "Installing UE4SS (the mod loader)"
    SetOutPath "$W"
    File "${STAGE}\DrainSim\Binaries\Win64\dwmapi.dll"
    SetOutPath "$W\ue4ss"
    File /r /x Hydrants "${STAGE}\DrainSim\Binaries\Win64\ue4ss\*.*"
    StrCpy $2 1
  ${Else}
    DetailPrint "UE4SS is already installed: kept as it is"
    StrCpy $2 0
  ${EndIf}

  DetailPrint "Installing the funtools mods"
  RMDir /r "$W\ue4ss\Mods\Hydrants\Scripts"
  SetOutPath "$W\ue4ss\Mods\Hydrants"
  File /r "${STAGE}\DrainSim\Binaries\Win64\ue4ss\Mods\Hydrants\*.*"
  SetOutPath "$INSTDIR\DrainSim\Content\Paks\LogicMods"
  File "${STAGE}\DrainSim\Content\Paks\LogicMods\HydrantTools.pak"

  WriteUninstaller "$INSTDIR\${UNEXE}"
  WriteRegStr HKLM "${UNKEY}" "DisplayName" "${NAME} (DrainSim mod)"
  WriteRegStr HKLM "${UNKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNKEY}" "Publisher" "spl1nt3r"
  WriteRegStr HKLM "${UNKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNKEY}" "UninstallString" '"$INSTDIR\${UNEXE}"'
  WriteRegStr HKLM "${UNKEY}" "URLInfoAbout" "https://github.com/ssjrocks/spl1nt3rs-funtools"
  WriteRegDWORD HKLM "${UNKEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNKEY}" "NoRepair" 1
  WriteRegDWORD HKLM "${UNKEY}" "InstalledUE4SS" $2
SectionEnd

Function un.onInit
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
FunctionEnd

Section "Uninstall"
  !insertmacro WaitForGameClosed un
  StrCpy $W "$INSTDIR\DrainSim\Binaries\Win64"
  RMDir /r "$W\ue4ss\Mods\Hydrants"
  Delete "$INSTDIR\DrainSim\Content\Paks\LogicMods\HydrantTools.pak"
  RMDir "$INSTDIR\DrainSim\Content\Paks\LogicMods"

  ; UE4SS only if funtools put it there; other people's mods in ue4ss\Mods stay
  ReadRegDWORD $2 HKLM "${UNKEY}" "InstalledUE4SS"
  ${If} $2 == 1
    Delete "$W\dwmapi.dll"
    Delete "$W\ue4ss\UE4SS.dll"
    Delete "$W\ue4ss\UE4SS-settings.ini"
    Delete "$W\ue4ss\LICENSE"
    Delete "$W\ue4ss\*.log"
    RMDir /r "$W\ue4ss\UE4SS_SDK_Backends"
    RMDir /r "$W\ue4ss\Mods\BPML_GenericFunctions"
    RMDir /r "$W\ue4ss\Mods\BPModLoaderMod"
    RMDir /r "$W\ue4ss\Mods\CheatManagerEnablerMod"
    RMDir /r "$W\ue4ss\Mods\ConsoleCommandsMod"
    RMDir /r "$W\ue4ss\Mods\ConsoleEnablerMod"
    RMDir /r "$W\ue4ss\Mods\Keybinds"
    RMDir /r "$W\ue4ss\Mods\LineTraceMod"
    RMDir /r "$W\ue4ss\Mods\SplitScreenMod"
    RMDir /r "$W\ue4ss\Mods\shared"
    Delete "$W\ue4ss\Mods\mods.txt"
    RMDir "$W\ue4ss\Mods"
    RMDir "$W\ue4ss"
  ${EndIf}

  Delete "$INSTDIR\${UNEXE}"
  DeleteRegKey HKLM "${UNKEY}"
SectionEnd
