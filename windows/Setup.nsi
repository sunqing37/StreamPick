Unicode true
!include "MUI2.nsh"
!include "x64.nsh"
!include "WinVer.nsh"
!define APP "StreamPick"
!define UNINSTALL "Software\Microsoft\Windows\CurrentVersion\Uninstall\StreamPick"
!define CHROME "Software\Google\Chrome\NativeMessagingHosts\io.streampick.host"
!define EDGE "Software\Microsoft\Edge\NativeMessagingHosts\io.streampick.host"

Name "拾流 StreamPick"
OutFile "../dist/StreamPick-Setup-x64.exe"
InstallDir "$LOCALAPPDATA\Programs\StreamPick"
RequestExecutionLevel user
SetCompressor zlib
Icon "StreamPick.ico"
UninstallIcon "StreamPick.ico"
VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "StreamPick"
VIAddVersionKey "FileDescription" "拾流安装程序"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "StreamPick"

!define MUI_ICON "StreamPick.ico"
!define MUI_UNICON "StreamPick.ico"
!define MUI_WELCOMEPAGE_TITLE "安装拾流 StreamPick ${VERSION}"
!define MUI_WELCOMEPAGE_TEXT "拾流将安装到当前用户目录，并注册 Chrome 和 Edge 的本机消息宿主。$\r$\n$\r$\n升级会保留下载记录和已保存的视频。请先关闭正在运行的拾流。"
!insertmacro MUI_PAGE_WELCOME
!insertmacro MUI_PAGE_INSTFILES
!define MUI_FINISHPAGE_RUN "$INSTDIR\StreamPick.exe"
!insertmacro MUI_PAGE_FINISH
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "SimpChinese"

!macro WaitForApp
wait:
    System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\StreamPick-Desktop") p.r0'
    StrCmp $0 0 ready
    System::Call 'kernel32::CloseHandle(p r0)'
    MessageBox MB_RETRYCANCEL|MB_ICONINFORMATION "请关闭拾流后再继续。" /SD IDCANCEL IDRETRY wait
    SetErrorLevel 2
    Abort
ready:
!macroend

Function .onInit
    ${IfNot} ${RunningX64}
    ${OrIfNot} ${AtLeastWin10}
        MessageBox MB_ICONSTOP "需要 Windows 10 或更高版本的 64 位系统。" /SD IDOK
        Abort
    ${EndIf}
    SetRegView 64
    SetShellVarContext current
FunctionEnd

Section
    !insertmacro WaitForApp
    SetOutPath "$INSTDIR"
    File /r /x "*.pdb" "../dist/StreamPick-win-x64/app/*"
    WriteUninstaller "$INSTDIR\Uninstall.exe"
    CreateShortcut "$SMPROGRAMS\StreamPick.lnk" "$INSTDIR\StreamPick.exe" "" "$INSTDIR\StreamPick.ico"
    CreateShortcut "$DESKTOP\拾流.lnk" "$INSTDIR\StreamPick.exe" "" "$INSTDIR\StreamPick.ico"
    WriteRegStr HKCU "${CHROME}" "" "$INSTDIR\io.streampick.host.json"
    WriteRegStr HKCU "${EDGE}" "" "$INSTDIR\io.streampick.host.json"
    WriteRegStr HKCU "${UNINSTALL}" "DisplayName" "拾流 StreamPick"
    WriteRegStr HKCU "${UNINSTALL}" "DisplayVersion" "${VERSION}"
    WriteRegStr HKCU "${UNINSTALL}" "DisplayIcon" "$INSTDIR\StreamPick.ico"
    WriteRegStr HKCU "${UNINSTALL}" "InstallLocation" "$INSTDIR"
    WriteRegStr HKCU "${UNINSTALL}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
    WriteRegDWORD HKCU "${UNINSTALL}" "NoModify" 1
    WriteRegDWORD HKCU "${UNINSTALL}" "NoRepair" 1
SectionEnd

Section "Uninstall"
    SetRegView 64
    SetShellVarContext current
    !insertmacro WaitForApp
    ReadRegStr $0 HKCU "${CHROME}" ""
    ${If} $0 == "$INSTDIR\io.streampick.host.json"
        DeleteRegKey HKCU "${CHROME}"
    ${EndIf}
    ReadRegStr $0 HKCU "${EDGE}" ""
    ${If} $0 == "$INSTDIR\io.streampick.host.json"
        DeleteRegKey HKCU "${EDGE}"
    ${EndIf}
    DeleteRegKey HKCU "${UNINSTALL}"
    Delete "$SMPROGRAMS\StreamPick.lnk"
    Delete "$DESKTOP\拾流.lnk"
    !include "../dist/StreamPick-win-x64/installed-files.nsh"
    Delete "$INSTDIR\Uninstall.exe"
    RMDir "$INSTDIR"
SectionEnd
