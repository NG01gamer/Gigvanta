; MicroWork installer (NSIS 3, Modern UI 2).
;
;   makensis -DVERSION=1.0.0 -DSOURCE_DIR=<deploy folder> -DOUTFILE=<path>\MicroWork-Setup.exe installer/MicroWork.nsi
;
; SOURCE_DIR is a self-contained app folder (microwork.exe + Qt DLLs, plugins
; and QML modules), made by windeployqt on Windows or deploy_windows.py when
; cross-compiling. makensis runs on Windows, Linux and macOS.

Unicode true
SetCompressor /SOLID lzma
SetCompressorDictSize 64

!ifndef VERSION
  !define VERSION "1.0.0"
!endif
!ifndef SOURCE_DIR
  !error "Pass -DSOURCE_DIR=<folder with microwork.exe and its runtime>"
!endif
!ifndef OUTFILE
  !define OUTFILE "MicroWork-Setup.exe"
!endif
!ifndef APP_URL
  !define APP_URL ""
!endif

!define APP_NAME   "MicroWork"
!define APP_EXE    "microwork.exe"
!define LAUNCHER   "microwork-launcher.exe"
!define PUBLISHER  "MicroWork"
!define UNINST_KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\MicroWork"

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

Var UpdateMode   ; 1 when started by the launcher as "Setup.exe /S /UPDATE"

!define MUI_ICON "..\assets\icons\microwork.ico"
!define MUI_UNICON "..\assets\icons\microwork.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "welcome.bmp"
!define MUI_UNWELCOMEFINISHPAGE_BITMAP "welcome.bmp"
!define MUI_HEADERIMAGE
!define MUI_HEADERIMAGE_RIGHT
!define MUI_HEADERIMAGE_BITMAP "header.bmp"
!define MUI_HEADERIMAGE_UNBITMAP "header.bmp"
!define MUI_ABORTWARNING
!define MUI_COMPONENTSPAGE_NODESC

; ---- Pages ----------------------------------------------------------------
!define MUI_WELCOMEPAGE_TEXT "$(WelcomeText)"
!insertmacro MUI_PAGE_WELCOME

; Shown as an information page: Next continues, nothing to accept.
!define MUI_PAGE_HEADER_TEXT "$(InfoTitle)"
!define MUI_PAGE_HEADER_SUBTEXT "$(InfoSubtitle)"
!define MUI_LICENSEPAGE_TEXT_TOP "$(InfoTop)"
!define MUI_LICENSEPAGE_BUTTON "$(^NextBtn)"
!define MUI_LICENSEPAGE_TEXT_BOTTOM " "
!insertmacro MUI_PAGE_LICENSE "install-info.txt"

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
LangString WelcomeText ${LANG_ENGLISH} "This will install MicroWork ${VERSION} on your computer.$\r$\n$\r$\nMicroWork connects young people in Prague with tutoring, pet sitting, event work and freelance gigs. Demo accounts stay on this PC; an account you create is stored online on MicroWork's server.$\r$\n$\r$\nClick Next to continue."
LangString WelcomeText ${LANG_CZECH}   "Tento průvodce nainstaluje MicroWork ${VERSION}.$\r$\n$\r$\nMicroWork propojuje mladé lidi v Praze s doučováním, hlídáním zvířat, brigádami na akcích a prací na volné noze. Ukázkové účty zůstávají v tomto počítači; účet, který si vytvoříte, je uložen online na serveru MicroWork.$\r$\n$\r$\nPokračujte kliknutím na Další."
LangString InfoTitle    ${LANG_ENGLISH} "Before you start"
LangString InfoTitle    ${LANG_CZECH}   "Než začnete"
LangString InfoSubtitle ${LANG_ENGLISH} "Demo accounts and where your data is kept"
LangString InfoSubtitle ${LANG_CZECH}   "Ukázkové účty a kde jsou uložena vaše data"
LangString InfoTop      ${LANG_ENGLISH} "Please read the following:"
LangString InfoTop      ${LANG_CZECH}   "Přečtěte si prosím:"
LangString SecApp       ${LANG_ENGLISH} "MicroWork (required)"
LangString SecApp       ${LANG_CZECH}   "MicroWork (povinné)"
LangString SecDesktop   ${LANG_ENGLISH} "Desktop shortcut"
LangString SecDesktop   ${LANG_CZECH}   "Zástupce na ploše"
LangString LaunchApp    ${LANG_ENGLISH} "Launch MicroWork"
LangString LaunchApp    ${LANG_CZECH}   "Spustit MicroWork"
LangString AppRunning   ${LANG_ENGLISH} "MicroWork is running. Close it, then click Retry."
LangString AppRunning   ${LANG_CZECH}   "MicroWork je spuštěný. Zavřete ho a klikněte na Opakovat."
LangString Needs64Bit   ${LANG_ENGLISH} "MicroWork needs a 64-bit version of Windows 10 or 11."
LangString Needs64Bit   ${LANG_CZECH}   "MicroWork vyžaduje 64bitovou verzi Windows 10 nebo 11."
LangString RemoveData   ${LANG_ENGLISH} "Also delete your MicroWork data on this PC (accounts, jobs, messages and settings)?"
LangString RemoveData   ${LANG_CZECH}   "Smazat také vaše data aplikace MicroWork v tomto počítači (účty, nabídky, zprávy a nastavení)?"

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

; True when $INSTDIR ends in "\MicroWork" (case-insensitive), so a recursive
; delete can never hit a folder like Documents that the user picked by mistake.
!macro IsOwnFolder RESULT
  StrCpy ${RESULT} "$INSTDIR" "" -10
  ${If} ${RESULT} == "\${APP_NAME}"
    StrCpy ${RESULT} 1
  ${Else}
    StrCpy ${RESULT} 0
  ${EndIf}
!macroend

!macro WaitForAppToClose
  !insertmacro WaitForFile "$INSTDIR\${APP_EXE}" app
  !insertmacro WaitForFile "$INSTDIR\${LAUNCHER}" launcher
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
  ; Shortcuts open the launcher, which installs updates before starting MicroWork.
  CreateShortcut "$SMPROGRAMS\${APP_NAME}.lnk" "$INSTDIR\${LAUNCHER}" "" "$INSTDIR\${APP_EXE}" 0
  WriteRegDWORD HKCU "${UNINST_KEY}" "DesktopShortcut" 0

  ; microwork:// links ("Open in MicroWork" on the website) open the launcher.
  ; --open-link tells it the rest is only a link: it ignores every other option,
  ; even ones smuggled in through quotes in a crafted link.
  WriteRegStr HKCU "Software\Classes\microwork" "" "URL:MicroWork link"
  WriteRegStr HKCU "Software\Classes\microwork" "URL Protocol" ""
  WriteRegStr HKCU "Software\Classes\microwork\DefaultIcon" "" '"$INSTDIR\${APP_EXE}",0'
  WriteRegStr HKCU "Software\Classes\microwork\shell\open\command" "" '"$INSTDIR\${LAUNCHER}" --open-link "%1"'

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
  ClearErrors
  ${GetParameters} $R0
  ${GetOptions} $R0 "/UPDATE" $R1
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
    ; Keep the desktop-shortcut choice made at the first install.
    ReadRegDWORD $R2 HKCU "${UNINST_KEY}" "DesktopShortcut"
    ${If} $R2 == 0
      !insertmacro UnselectSection ${SecDesktop}
    ${EndIf}
  ${EndIf}
  ${IfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "$(Needs64Bit)" /SD IDOK
    Abort
  ${EndIf}
FunctionEnd

Function .onVerifyInstDir
  ; Always install into a folder of our own (Browse… appends \MicroWork).
  !insertmacro IsOwnFolder $R0
  ${If} $R0 != 1
    Abort
  ${EndIf}
FunctionEnd

Function .onInstSuccess
  ${If} $UpdateMode == 1
    Exec '"$INSTDIR\${LAUNCHER}" --just-updated'
  ${EndIf}
FunctionEnd

; A silent update was started by the launcher, which has already exited:
; reopen it so the person still gets their (previous) app.
Function .onInstFailed
  ${If} $UpdateMode == 1
  ${AndIf} ${FileExists} "$INSTDIR\${LAUNCHER}"
    Exec '"$INSTDIR\${LAUNCHER}" --just-updated'
  ${EndIf}
FunctionEnd

; ---- Uninstall ------------------------------------------------------------
Section "Uninstall"
  !insertmacro WaitForAppToClose
  Delete "$SMPROGRAMS\${APP_NAME}.lnk"
  Delete "$DESKTOP\${APP_NAME}.lnk"
  DeleteRegKey HKCU "${UNINST_KEY}"
  DeleteRegKey HKCU "Software\Classes\microwork"
  !insertmacro IsOwnFolder $R0
  ${If} $R0 == 1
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
  ; Qt stores it in %LOCALAPPDATA%\MicroWork\MicroWork and HKCU\Software\MicroWork.
  MessageBox MB_YESNO|MB_ICONQUESTION|MB_DEFBUTTON2 "$(RemoveData)" /SD IDNO IDNO keep_data
    RMDir /r "$LOCALAPPDATA\MicroWork"
    DeleteRegKey HKCU "Software\MicroWork"
  keep_data:
SectionEnd
