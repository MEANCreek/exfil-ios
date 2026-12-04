; Exfil PC installer. Built by release.sh (or by hand) with NSIS:
;   makensis -DVERSION=0.2.2 installer/exfilpc.nsi
; Needs dist/ExfilPC.exe built first. Installs it to
; C:\Program Files\Exfil PC, adds Start menu and
; desktop shortcuts and an entry in Settings > Apps, then opens Exfil PC.

Unicode true
!ifndef VERSION
  !define VERSION "0.0.0"
!endif
!define APP "Exfil PC"
!define EXE "ExfilPC.exe"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\ExfilPC"

Name "${APP}"
OutFile "../dist/ExfilPC-Setup.exe"
InstallDir "$PROGRAMFILES64\${APP}"
RequestExecutionLevel admin ; installing to Program Files needs it, and so does Exfil PC
SetCompressor /SOLID lzma
BrandingText "${APP} ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${APP}"
VIAddVersionKey "FileDescription" "${APP} installer"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" ""

!include "MUI2.nsh"
!include "x64.nsh"
!include "LogicLib.nsh"

!define MUI_ICON "exfilpc.ico"
!define MUI_UNICON "exfilpc.ico"
!define MUI_ABORTWARNING
!define MUI_WELCOMEPAGE_TITLE "Set up ${APP}"
!define MUI_WELCOMEPAGE_TEXT "${APP} gets this PC ready to stream games to Exfil on your iPhone.$\r$\n$\r$\nIt installs to Program Files and adds shortcuts to the Start menu and desktop. After it opens, press SET UP THIS PC."
!define MUI_FINISHPAGE_RUN "$INSTDIR\${EXE}"
!define MUI_FINISHPAGE_RUN_TEXT "Open ${APP} now"

!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "English"

Function .onInit
  ${If} ${IsNativeARM64}
    MessageBox MB_ICONSTOP "${APP} needs a PC with an Intel or AMD processor. Apollo, the streaming host it sets up, doesn't run on ARM PCs."
    Abort
  ${EndIf}
  ${IfNot} ${RunningX64}
    MessageBox MB_ICONSTOP "${APP} needs 64-bit Windows 10 or 11."
    Abort
  ${EndIf}
  SetRegView 64
FunctionEnd

Function un.onInit
  SetRegView 64
FunctionEnd

Section "Install"
  SetShellVarContext all
  ; An open copy (or an older version) would lock the file
  nsExec::Exec 'taskkill /f /im "${EXE}"'
  Sleep 500

  SetOutPath "$INSTDIR"
  File "../dist/ExfilPC.exe"
  File "exfilpc.ico"
  Delete "$INSTDIR\${EXE}.old"
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  CreateShortcut "$SMPROGRAMS\${APP}.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\exfilpc.ico" 0 SW_SHOWNORMAL "" "Set up this PC for Exfil"
  CreateShortcut "$DESKTOP\${APP}.lnk" "$INSTDIR\${EXE}" "" "$INSTDIR\exfilpc.ico" 0 SW_SHOWNORMAL "" "Set up this PC for Exfil"

  WriteRegStr HKLM "${UNINSTKEY}" "DisplayName" "${APP}"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKLM "${UNINSTKEY}" "Publisher" "Exfil"
  WriteRegStr HKLM "${UNINSTKEY}" "DisplayIcon" "$INSTDIR\exfilpc.ico"
  WriteRegStr HKLM "${UNINSTKEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKLM "${UNINSTKEY}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKLM "${UNINSTKEY}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegStr HKLM "${UNINSTKEY}" "URLInfoAbout" "https://github.com/MEANCreek/exfil-pc"
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoModify" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "NoRepair" 1
  WriteRegDWORD HKLM "${UNINSTKEY}" "EstimatedSize" 9000
SectionEnd

Section "Uninstall"
  SetShellVarContext all
  nsExec::Exec 'taskkill /f /im "${EXE}"'
  nsExec::Exec 'schtasks /delete /tn "Exfil PC" /f' ; the "Start with Windows" task Exfil PC made
  Sleep 500
  Delete "$SMPROGRAMS\${APP}.lnk"
  Delete "$DESKTOP\${APP}.lnk"
  Delete "$INSTDIR\${EXE}"
  Delete "$INSTDIR\${EXE}.old"
  Delete "$INSTDIR\exfilpc.ico"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  DeleteRegKey HKLM "${UNINSTKEY}"
  ; Apollo, Tailscale and Exfil PC's settings and backups in ProgramData stay:
  ; removing Exfil PC shouldn't stop the PC from streaming.
SectionEnd
