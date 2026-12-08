; Gigvanta installer (NSIS 3, Modern UI 2).
;
;   makensis -DVERSION=1.2.0 -DSOURCE_DIR=<deploy folder> -DOUTFILE=<path>\Gigvanta-Setup.exe installer/Gigvanta.nsi
;
; SOURCE_DIR is a self-contained app folder (gigvanta.exe + Qt DLLs, plugins
; and QML modules), made by windeployqt on Windows or deploy_windows.py when
; cross-compiling. makensis runs on Windows, Linux and macOS.
;
; Gigvanta was called MicroWork up to 1.0.0. Installing Gigvanta over a
; MicroWork install (by hand, or as an update started by MicroWork's launcher
; with /S /UPDATE) replaces it: MicroWork's program files, shortcuts,
; microwork:// registration and Installed-apps entry are removed. Its data in
; %LOCALAPPDATA%\MicroWork is kept; Gigvanta copies it on first start.

Unicode true
SetCompressor /SOLID lzma
SetCompressorDictSize 64

!ifndef VERSION
  !define VERSION "1.2.0"
!endif
!ifndef SOURCE_DIR
  !error "Pass -DSOURCE_DIR=<folder with gigvanta.exe and its runtime>"
!endif
!ifndef OUTFILE
  !define OUTFILE "Gigvanta-Setup.exe"
!endif
!ifndef APP_URL
  !define APP_URL ""
!endif

!define APP_NAME   "Gigvanta"
!define APP_EXE    "gigvanta.exe"
!define LAUNCHER   "gigvanta-launcher.exe"
!define PUBLISHER  "Gigvanta"
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\Gigvanta"
; Where Windows keeps the shortcuts of icons pinned to the taskbar.
!define TASKBAR_PINS "$QUICKLAUNCH\User Pinned\TaskBar"

; What MicroWork 1.0.0 installed.
!define LEGACY_NAME     "MicroWork"
!define LEGACY_EXE      "microwork.exe"
!define LEGACY_LAUNCHER "microwork-launcher.exe"
!define LEGACY_KEY      "Software\Microsoft\Windows\CurrentVersion\Uninstall\MicroWork"

Name "${APP_NAME}"
OutFile "${OUTFILE}"
; Per-user install: no administrator prompt, like most modern desktop apps.
RequestExecutionLevel user
InstallDir "$LOCALAPPDATA\Programs\${APP_NAME}"
InstallDirRegKey HKCU "${UNINST_KEY}" "InstallLocation"
BrandingText "${APP_NAME} ${VERSION}"
ShowInstDetails nevershow
ShowUninstDetails nevershow

VIProductVersion "${VERSION}.0"
VIAddVersionKey /LANG=0 "ProductName" "${APP_NAME}"
VIAddVersionKey /LANG=0 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=0 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=0 "FileDescription" "${APP_NAME} installer"
VIAddVersionKey /LANG=0 "CompanyName" "${PUBLISHER}"
VIAddVersionKey /LANG=0 "LegalCopyright" "${PUBLISHER}"

!include "MUI2.nsh"
!include "LogicLib.nsh"
!include "FileFunc.nsh"
!include "x64.nsh"
!include "Sections.nsh"

Var UpdateMode   ; 1 when started by a launcher as "Setup.exe /S /UPDATE"
Var LegacyDir    ; MicroWork's install folder, when MicroWork is installed

!define MUI_ICON "..\assets\icons\gigvanta.ico"
!define MUI_UNICON "..\assets\icons\gigvanta.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "welcome.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "welcome.bmp"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_RIGHT
!define MUI_HEADERIMAGE_BITMAP "header.bmp"
!define MUI_HEADERIMAGE_UNBITMAP "header.bmp"
!define MUI_ABORTWARNING
!define MUI_COMPONENTSPAGE_NODESC
; Remember the language chosen at install, so the uninstaller uses it instead
; of asking again. The installer still asks (with it preselected).
!define MUI_LANGDLL_REGISTRY_ROOT HKCU
!define MUI_LANGDLL_REGISTRY_KEY "${UNINST_KEY}"
!define MUI_LANGDLL_REGISTRY_VALUENAME "Language"
!define MUI_LANGDLL_ALWAYSSHOW

; ---- Pages ----------------------------------------------------------------
!define MUI_WELCOMEPAGE_TEXT "$(WelcomeText)"
!insertmacro MUI_PAGE_WELCOME

; Shown as an information page: Next continues, nothing to accept.
!define MUI_PAGE_HEADER_TEXT "$(InfoTitle)"
!define MUI_PAGE_HEADER_SUBTEXT "$(InfoSubtitle)"
!define MUI_LICENSEPAGE_TEXT_TOP "$(InfoTop)"
!define MUI_LICENSEPAGE_BUTTON "$(^NextBtn)"
!define MUI_LICENSEPAGE_TEXT_BOTTOM " "
!insertmacro MUI_PAGE_LICENSE $(InfoFile)

!insertmacro MUI_PAGE_COMPONENTS
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES

!define MUI_FINISHPAGE_RUN "$INSTDIR\${LAUNCHER}"
!define MUI_FINISHPAGE_RUN_PARAMETERS "--just-updated"
!define MUI_FINISHPAGE_RUN_TEXT "$(LaunchApp)"
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "English"
!insertmacro MUI_LANGUAGE "Czech"
!insertmacro MUI_RESERVEFILE_LANGDLL

; ---- Strings --------------------------------------------------------------
; The "Before you start" text (demo accounts, what is public, where data is kept).
LicenseLangString InfoFile ${LANG_ENGLISH} "install-info.txt"
LicenseLangString InfoFile ${LANG_CZECH}   "install-info.cs.txt"
LangString WelcomeText ${LANG_ENGLISH} "This will install Gigvanta ${VERSION} on your computer.$\r$\n$\r$\nGigvanta connects young people in Prague and across Czechia with tutoring, pet sitting, event work and freelance gigs. Start small. Go further.$\r$\n$\r$\nGigvanta was called MicroWork. If MicroWork is installed, Gigvanta replaces it and keeps your accounts, jobs, messages and settings.$\r$\n$\r$\nClick Next to continue."
LangString WelcomeText ${LANG_CZECH}   "Tento průvodce nainstaluje Gigvanta ${VERSION}.$\r$\n$\r$\nGigvanta propojuje mladé lidi v Praze a po celém Česku s doučováním, hlídáním zvířat, brigádami na akcích a prací na volné noze. Začněte v malém. Dojděte dál.$\r$\n$\r$\nGigvanta se dříve jmenovala MicroWork. Pokud máte MicroWork nainstalovaný, Gigvanta ho nahradí a zachová vaše účty, nabídky, zprávy a nastavení.$\r$\n$\r$\nPokračujte kliknutím na Další."
LangString InfoTitle    ${LANG_ENGLISH} "Before you start"
LangString InfoTitle    ${LANG_CZECH}   "Než začnete"
LangString InfoSubtitle ${LANG_ENGLISH} "Demo accounts and where your data is kept"
LangString InfoSubtitle ${LANG_CZECH}   "Ukázkové účty a kde jsou uložena vaše data"
LangString InfoTop      ${LANG_ENGLISH} "Please read the following:"
LangString InfoTop      ${LANG_CZECH}   "Přečtěte si prosím:"
LangString SecApp       ${LANG_ENGLISH} "Gigvanta (required)"
LangString SecApp       ${LANG_CZECH}   "Gigvanta (povinné)"
LangString SecDesktop   ${LANG_ENGLISH} "Desktop shortcut"
LangString SecDesktop   ${LANG_CZECH}   "Zástupce na ploše"
LangString LaunchApp    ${LANG_ENGLISH} "Launch Gigvanta"
LangString LaunchApp    ${LANG_CZECH}   "Spustit Gigvanta"
LangString AppRunning   ${LANG_ENGLISH} "Gigvanta (or MicroWork) is running. Close it, then click Retry."
LangString AppRunning   ${LANG_CZECH}   "Gigvanta (nebo MicroWork) je spuštěná. Zavřete ji a klikněte na Opakovat."
LangString Needs64Bit   ${LANG_ENGLISH} "Gigvanta needs a 64-bit version of Windows 10 or 11."
LangString Needs64Bit   ${LANG_CZECH}   "Gigvanta vyžaduje 64bitovou verzi Windows 10 nebo 11."
LangString RemoveData   ${LANG_ENGLISH} "Also delete your Gigvanta data on this PC (accounts, jobs, messages and settings), including the copy kept from MicroWork?"
LangString RemoveData   ${LANG_CZECH}   "Smazat také vaše data aplikace Gigvanta v tomto počítači (účty, nabídky, zprávy a nastavení), včetně kopie ponechané z aplikace MicroWork?"
LangString LinkName     ${LANG_ENGLISH} "Gigvanta link"
LangString LinkName     ${LANG_CZECH}   "Odkaz Gigvanta"

; ---- Helpers --------------------------------------------------------------
; Waits until FILE can be replaced (i.e. the program isn't running). Windows
; lets a running .exe be renamed, but not opened for writing, so that is the
; probe. During a silent update the launcher is still closing, so wait quietly
; for up to 15 s before giving up; interactive installs ask straight away.
!macro WaitForFile FILE ID
  ${If} ${FileExists} "${FILE}"
    StrCpy $R9 0
    retry_${ID}:
    ClearErrors
    FileOpen $R8 "${FILE}" a
    ${If} ${Errors}
      ${If} ${Silent}
      ${AndIf} $R9 < 30
        IntOp $R9 $R9 + 1
        Sleep 500
        Goto retry_${ID}
      ${EndIf}
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "$(AppRunning)" /SD IDCANCEL IDRETRY retry_${ID}
      Abort
    ${EndIf}
    FileClose $R8
  ${EndIf}
!macroend

; True when DIR ends in "\NAME" (case-insensitive), so a recursive delete can
; never hit a folder like Documents that the user picked by mistake.
!macro EndsWithFolder RESULT DIR NAME
  StrLen $R7 "\${NAME}"
  IntOp $R7 0 - $R7
  StrCpy ${RESULT} "${DIR}" "" $R7
  ${If} ${RESULT} == "\${NAME}"
    StrCpy ${RESULT} 1
  ${Else}
    StrCpy ${RESULT} 0
  ${EndIf}
!macroend
!macro IsOwnFolder RESULT
  !insertmacro EndsWithFolder ${RESULT} "$INSTDIR" "${APP_NAME}"
!macroend

; True when DIR is, or holds, Gigvanta's data: %LOCALAPPDATA%\Gigvanta is Qt's
; data root (the data itself is in its Gigvanta\ subfolder). The program must
; never live there, or uninstalling would delete the data with it.
!macro IsDataFolder RESULT DIR
  StrCpy ${RESULT} 0
  ${If} "${DIR}" == "$LOCALAPPDATA\${APP_NAME}"
  ${OrIf} ${FileExists} "${DIR}\${APP_NAME}\*.*"
    StrCpy ${RESULT} 1
  ${EndIf}
!macroend

!macro WaitForAppToClose
  !insertmacro WaitForFile "$INSTDIR\${APP_EXE}" app
  !insertmacro WaitForFile "$INSTDIR\${LAUNCHER}" launcher
!macroend

; Removes MicroWork 1.0.0's program, never its data (%LOCALAPPDATA%\MicroWork,
; HKCU\Software\MicroWork). Runs after Gigvanta's files are in place, so a
; failure here can't leave the person without an app.
Function RemoveLegacyInstall
  ${If} $LegacyDir != ""
  ${AndIf} ${FileExists} "$LegacyDir\*.*"
    ; Its own uninstaller knows exactly what it installed. Silent, it keeps
    ; the data (its "delete data?" question defaults to No). Skipped if the
    ; install folder somehow holds the data folder: that uninstaller deletes
    ; any folder named MicroWork recursively.
    ${If} ${FileExists} "$LegacyDir\uninstall.exe"
    ${AndIfNot} ${FileExists} "$LegacyDir\${LEGACY_NAME}\*.*"
      ClearErrors
      ExecWait '"$LegacyDir\uninstall.exe" /S _?=$LegacyDir' $R0
      DetailPrint "MicroWork uninstaller finished ($R0)"
    ${EndIf}
    ; Whatever is left of the program (only files it installs).
    Delete "$LegacyDir\${LEGACY_EXE}"
    Delete "$LegacyDir\${LEGACY_LAUNCHER}"
    Delete "$LegacyDir\uninstall.exe"
    Delete "$LegacyDir\*.dll"
    Delete "$LegacyDir\qt.conf"
    RMDir /r "$LegacyDir\qml"
    RMDir /r "$LegacyDir\platforms"
    RMDir /r "$LegacyDir\imageformats"
    RMDir /r "$LegacyDir\iconengines"
    RMDir /r "$LegacyDir\sqldrivers"
    RMDir /r "$LegacyDir\styles"
    RMDir /r "$LegacyDir\tls"
    RMDir /r "$LegacyDir\generic"
    RMDir /r "$LegacyDir\networkinformation"
    RMDir /r "$LegacyDir\translations"
    RMDir "$LegacyDir"   ; only if now empty
  ${EndIf}
  Delete "$SMPROGRAMS\${LEGACY_NAME}.lnk"
  Delete "$DESKTOP\${LEGACY_NAME}.lnk"
  ; A MicroWork icon pinned to the taskbar would point at the program just
  ; removed. Point it at Gigvanta instead, keeping the file name Windows
  ; knows the pin by, so the icon in the taskbar keeps working.
  ${If} ${FileExists} "${TASKBAR_PINS}\${LEGACY_NAME}.lnk"
    CreateShortcut "${TASKBAR_PINS}\${LEGACY_NAME}.lnk" "$INSTDIR\${LAUNCHER}" "" "$INSTDIR\${APP_EXE}" 0 SW_SHOWNORMAL "" "${APP_NAME}"
  ${EndIf}
  DeleteRegKey HKCU "${LEGACY_KEY}"
  ; Software\Classes\microwork is written again below, now for Gigvanta.
FunctionEnd

; Registers SCHEME:// links to open the launcher. --open-link tells it the
; rest is only a link: it ignores every other option, even ones smuggled in
; through quotes in a crafted link.
!macro RegisterScheme SCHEME
  WriteRegStr HKCU "Software\Classes\${SCHEME}" "" "URL:$(LinkName)"
  WriteRegStr HKCU "Software\Classes\${SCHEME}" "URL Protocol" ""
  WriteRegStr HKCU "Software\Classes\${SCHEME}\DefaultIcon" "" '"$INSTDIR\${APP_EXE}",0'
  WriteRegStr HKCU "Software\Classes\${SCHEME}\shell\open\command" "" '"$INSTDIR\${LAUNCHER}" --open-link "%1"'
!macroend

Function un.onInit
  SetShellVarContext current
  !insertmacro MUI_UNGETLANGUAGE
FunctionEnd

; ---- Install --------------------------------------------------------------
Section "$(SecApp)" SecMain
  SectionIn RO
  SetOutPath "$INSTDIR"
  !insertmacro WaitForAppToClose
  ${If} $LegacyDir != ""
    ; MicroWork's launcher started this update and is closing; its app may
    ; still be open.
    !insertmacro WaitForFile "$LegacyDir\${LEGACY_EXE}" legacyapp
    !insertmacro WaitForFile "$LegacyDir\${LEGACY_LAUNCHER}" legacylauncher
  ${EndIf}

  ; Unpack the new version beside the old one first, so a failure here (disk
  ; full, antivirus lock) leaves the installed version untouched.
  RMDir /r "$INSTDIR\.staging"
  SetOutPath "$INSTDIR\.staging"
  File /r "${SOURCE_DIR}\*.*"
  SetOutPath "$INSTDIR"

  ; Remove the previous runtime so no stale DLLs or QML modules remain.
  ; User data lives elsewhere and is untouched.
  RMDir /r "$INSTDIR\qml"
  RMDir /r "$INSTDIR\platforms"
  RMDir /r "$INSTDIR\imageformats"
  RMDir /r "$INSTDIR\iconengines"
  RMDir /r "$INSTDIR\sqldrivers"
  RMDir /r "$INSTDIR\styles"
  RMDir /r "$INSTDIR\tls"
  Delete "$INSTDIR\*.dll"

  ; Move each staged item into place (renames within one folder).
  FindFirst $R0 $R1 "$INSTDIR\.staging\*"
  ${DoWhile} $R1 != ""
    ${If} $R1 != "."
    ${AndIf} $R1 != ".."
      ${If} ${FileExists} "$INSTDIR\.staging\$R1\*.*"
        RMDir /r "$INSTDIR\$R1"
      ${Else}
        Delete "$INSTDIR\$R1"
      ${EndIf}
      ClearErrors
      Rename "$INSTDIR\.staging\$R1" "$INSTDIR\$R1"
      ${If} ${Errors}
        DetailPrint "Could not move $R1 into place"
        FindClose $R0
        Abort
      ${EndIf}
    ${EndIf}
    FindNext $R0 $R1
  ${Loop}
  FindClose $R0
  RMDir /r "$INSTDIR\.staging"

  WriteUninstaller "$INSTDIR\uninstall.exe"

  ; Gigvanta is in place: now MicroWork can go (program only, not data).
  Call RemoveLegacyInstall

  ; Shortcuts open the launcher, which installs updates before starting Gigvanta.
  CreateShortcut "$SMPROGRAMS\${APP_NAME}.lnk" "$INSTDIR\${LAUNCHER}" "" "$INSTDIR\${APP_EXE}" 0
  ; No desktop shortcut unless its section (next) is selected: unchecking it
  ; on a reinstall removes the one made before.
  Delete "$DESKTOP\${APP_NAME}.lnk"
  WriteRegDWORD HKCU "${UNINST_KEY}" "DesktopShortcut" 0
  ; Also written here because silent installs skip the page that saves it.
  WriteRegStr HKCU "${UNINST_KEY}" "Language" "$LANGUAGE"

  ; gigvanta:// links ("Open in Gigvanta" on the website), and microwork://
  ; links shared before the rename, open the launcher.
  !insertmacro RegisterScheme "gigvanta"
  !insertmacro RegisterScheme "microwork"

  ; Installed apps / Programs and Features entry.
  WriteRegStr   HKCU "${UNINST_KEY}" "DisplayName"          "${APP_NAME}"
  WriteRegStr   HKCU "${UNINST_KEY}" "DisplayVersion"       "${VERSION}"
  WriteRegStr   HKCU "${UNINST_KEY}" "Publisher"            "${PUBLISHER}"
  WriteRegStr   HKCU "${UNINST_KEY}" "DisplayIcon"          "$INSTDIR\${APP_EXE}"
  WriteRegStr   HKCU "${UNINST_KEY}" "InstallLocation"      "$INSTDIR"
  WriteRegStr   HKCU "${UNINST_KEY}" "UninstallString"      '"$INSTDIR\uninstall.exe"'
  WriteRegStr   HKCU "${UNINST_KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  !if "${APP_URL}" != ""
    WriteRegStr HKCU "${UNINST_KEY}" "URLInfoAbout"         "${APP_URL}"
  !endif
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINST_KEY}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "${UNINST_KEY}" "EstimatedSize" "$0"
SectionEnd

Section "$(SecDesktop)" SecDesktop
  CreateShortcut "$DESKTOP\${APP_NAME}.lnk" "$INSTDIR\${LAUNCHER}" "" "$INSTDIR\${APP_EXE}" 0
  WriteRegDWORD HKCU "${UNINST_KEY}" "DesktopShortcut" 1
SectionEnd

Function .onInit
  SetShellVarContext current
  !insertmacro MUI_LANGDLL_DISPLAY

  ; MicroWork 1.0.0 installed? Then Gigvanta goes beside it (…\Programs\Gigvanta
  ; next to …\Programs\MicroWork) unless Gigvanta was installed before.
  ReadRegStr $LegacyDir HKCU "${LEGACY_KEY}" "InstallLocation"
  ${If} $LegacyDir != ""
    ReadRegStr $R3 HKCU "${UNINST_KEY}" "InstallLocation"
    ${If} $R3 == ""
      ${GetParent} "$LegacyDir" $R4
      ${If} $R4 != ""
        StrCpy $INSTDIR "$R4\${APP_NAME}"
      ${EndIf}
      ; MicroWork installed into its own data root (Browse… to %LOCALAPPDATA%
      ; gave %LOCALAPPDATA%\MicroWork): "beside it" would be Gigvanta's data
      ; root, so use the default folder instead.
      !insertmacro IsDataFolder $R5 "$INSTDIR"
      ${If} $R5 == 1
      ${OrIf} ${FileExists} "$LegacyDir\${LEGACY_NAME}\*.*"
        StrCpy $INSTDIR "$LOCALAPPDATA\Programs\${APP_NAME}"
      ${EndIf}
    ${EndIf}
  ${EndIf}

  ClearErrors
  ${GetParameters} $R0
  ${GetOptions} $R0 "/UPDATE" $R1
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}

  ; Keep the desktop-shortcut choice made at the last install (MicroWork's,
  ; when this replaces MicroWork), in updates and when run again by hand.
  ClearErrors
  ReadRegDWORD $R2 HKCU "${UNINST_KEY}" "DesktopShortcut"
  ${If} ${Errors}
    ClearErrors
    ReadRegDWORD $R2 HKCU "${LEGACY_KEY}" "DesktopShortcut"
  ${EndIf}
  ${If} ${Errors}
    ; No choice stored: a first install offers the shortcut; a silent update
    ; never adds one the person didn't ask for.
    ${If} $UpdateMode == 1
      !insertmacro UnselectSection ${SecDesktop}
    ${EndIf}
  ${ElseIf} $R2 == 0
    !insertmacro UnselectSection ${SecDesktop}
  ${EndIf}
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "$(Needs64Bit)" /SD IDOK
    Abort
  ${EndIf}
FunctionEnd

Function .onVerifyInstDir
  ; Always install into a folder of our own (Browse… appends \Gigvanta).
  !insertmacro IsOwnFolder $R0
  ${If} $R0 != 1
    Abort
  ${EndIf}
  ; …but never Gigvanta's data folder (%LOCALAPPDATA%\Gigvanta).
  !insertmacro IsDataFolder $R0 "$INSTDIR"
  ${If} $R0 == 1
    Abort
  ${EndIf}
FunctionEnd

Function .onInstSuccess
  ${If} $UpdateMode == 1
    Exec '"$INSTDIR\${LAUNCHER}" --just-updated'
  ${EndIf}
FunctionEnd

; A silent update was started by a launcher, which has already exited:
; reopen one so the person still gets their (previous) app.
Function .onInstFailed
  ${If} $UpdateMode == 1
    ${If} ${FileExists} "$INSTDIR\${LAUNCHER}"
      Exec '"$INSTDIR\${LAUNCHER}" --just-updated'
    ${ElseIf} $LegacyDir != ""
    ${AndIf} ${FileExists} "$LegacyDir\${LEGACY_LAUNCHER}"
      Exec '"$LegacyDir\${LEGACY_LAUNCHER}" --just-updated'
    ${EndIf}
  ${EndIf}
FunctionEnd

; ---- Uninstall ------------------------------------------------------------
Section "Uninstall"
  !insertmacro WaitForAppToClose
  Delete "$SMPROGRAMS\${APP_NAME}.lnk"
  Delete "$DESKTOP\${APP_NAME}.lnk"
  ; Taskbar icons that would point at the removed program: Gigvanta's own,
  ; and MicroWork's pointed at Gigvanta during the upgrade (unless MicroWork
  ; has been installed again since).
  Delete "${TASKBAR_PINS}\${APP_NAME}.lnk"
  ReadRegStr $R1 HKCU "${LEGACY_KEY}" "InstallLocation"
  ${If} $R1 == ""
    Delete "${TASKBAR_PINS}\${LEGACY_NAME}.lnk"
  ${EndIf}
  DeleteRegKey HKCU "${UNINST_KEY}"
  DeleteRegKey HKCU "Software\Classes\gigvanta"
  ; microwork:// is ours since Gigvanta replaced MicroWork; remove it unless a
  ; MicroWork install registered it again since.
  ReadRegStr $R1 HKCU "Software\Classes\microwork\shell\open\command" ""
  StrLen $R2 "$INSTDIR\${LAUNCHER}"
  StrCpy $R3 $R1 $R2 1
  ${If} $R3 == "$INSTDIR\${LAUNCHER}"
    DeleteRegKey HKCU "Software\Classes\microwork"
  ${EndIf}
  ; A folder of our own is removed whole, unless Gigvanta's data is in it
  ; (an install from before this check in %LOCALAPPDATA%\Gigvanta): then only
  ; the program files go, whatever the answer about data below.
  !insertmacro IsOwnFolder $R0
  !insertmacro IsDataFolder $R4 "$INSTDIR"
  ${If} $R0 == 1
  ${AndIf} $R4 != 1
    RMDir /r "$INSTDIR"
  ${Else}
    ; Not our own folder: remove only what we installed.
    Delete "$INSTDIR\${APP_EXE}"
    Delete "$INSTDIR\${LAUNCHER}"
    Delete "$INSTDIR\*.dll"
    Delete "$INSTDIR\uninstall.exe"
    RMDir /r "$INSTDIR\qml"
    RMDir /r "$INSTDIR\platforms"
    RMDir /r "$INSTDIR\imageformats"
    RMDir /r "$INSTDIR\iconengines"
    RMDir /r "$INSTDIR\sqldrivers"
    RMDir /r "$INSTDIR\styles"
    RMDir /r "$INSTDIR\tls"
    RMDir "$INSTDIR"
  ${EndIf}

  ; Data is kept by default so reinstalling doesn't lose anything.
  ; Qt stores it in %LOCALAPPDATA%\Gigvanta\Gigvanta and HKCU\Software\Gigvanta;
  ; MicroWork's (copied on Gigvanta's first start) stays in the MicroWork ones.
  MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "$(RemoveData)" /SD IDNO IDNO keep_data
    RMDir /r "$LOCALAPPDATA\${APP_NAME}"
    DeleteRegKey HKCU "Software\${APP_NAME}"
    RMDir /r "$LOCALAPPDATA\${LEGACY_NAME}"
    DeleteRegKey HKCU "Software\${LEGACY_NAME}"
  keep_data:
SectionEnd
