param([string]$YtDlp, [switch]$ReusePublish)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot
$dist = Join-Path $repo 'dist'
$package = Join-Path $dist 'StreamPick-win-x64'
$app = Join-Path $package 'app'
if (!$ReusePublish) {
    dotnet publish "$PSScriptRoot\StreamPick.csproj" -c Release -r win-x64 --self-contained -o $app
    if ($LASTEXITCODE -ne 0) { throw 'Publish failed.' }
}
if (!(Test-Path -LiteralPath "$app\StreamPick.exe")) { throw 'Missing published application.' }
foreach ($resource in 'StreamPick.pri','App.xbf','MainWindow.xbf','StreamPick.ico','io.streampick.host.json') {
    if (!(Test-Path -LiteralPath (Join-Path $app $resource))) { throw "Missing WinUI resource: $resource" }
}
$tools = Join-Path $app 'tools'
New-Item -Path $tools -ItemType Directory -Force | Out-Null
if (!$YtDlp) {
    $YtDlp = Join-Path $dist 'yt-dlp-2026.12.12.exe'
    if (!(Test-Path -LiteralPath $YtDlp)) {
        Invoke-WebRequest 'https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp.exe' -OutFile $YtDlp
    }
}
if ((Get-FileHash -LiteralPath $YtDlp -Algorithm SHA256).Hash -ne '4ecf269cf8d492df9a1e5c8b52658a2b531bb18cb7739045229707fa3d8c76b6') {
    throw 'Unexpected yt-dlp checksum.'
}
Copy-Item -LiteralPath $YtDlp -Destination "$tools\yt-dlp.exe" -Force
foreach ($name in 'ffmpeg.exe','ffprobe.exe') {
    Copy-Item -LiteralPath (Get-Command $name -CommandType Application | Select-Object -First 1).Source -Destination $tools -Force
}
$ffmpegRoot = Split-Path (Split-Path (Get-Command ffmpeg.exe -CommandType Application | Select-Object -First 1).Source)
if (Test-Path -LiteralPath "$ffmpegRoot\LICENSE") {
    Copy-Item -LiteralPath "$ffmpegRoot\LICENSE" -Destination "$tools\FFmpeg-LICENSE.txt" -Force
}
if (Test-Path -LiteralPath "$ffmpegRoot\README.txt") {
    Copy-Item -LiteralPath "$ffmpegRoot\README.txt" -Destination "$tools\FFmpeg-README.txt" -Force
}
Copy-Item -LiteralPath "$PSScriptRoot\ThirdParty.md" -Destination $tools -Force
$extension = Join-Path $app 'extension'
New-Item -ItemType Directory -Path $extension -Force | Out-Null
Copy-Item -Path "$repo\extension\*" -Destination $extension -Recurse -Force
tar.exe -a -cf "$dist\StreamPick-extension.zip" -C $extension .
if ($LASTEXITCODE -ne 0) { throw 'Extension packaging failed.' }

# List installed files explicitly. Never recursively delete a user-selected directory.
$entries = Get-ChildItem -LiteralPath $app -Recurse -Force
$deletions = foreach ($entry in ($entries | Sort-Object FullName -Descending)) {
    if ($entry.Extension -eq '.pdb') { continue }
    $relative = $entry.FullName.Substring($app.Length + 1).Replace('$','$$')
    $command = if ($entry.PSIsContainer) { 'RMDir' } else { 'Delete' }
    '{0} "$INSTDIR\{1}"' -f $command, $relative
}
[IO.File]::WriteAllLines("$package\installed-files.nsh", [string[]]$deletions, [Text.UTF8Encoding]::new($true))
$version = ([xml](Get-Content "$PSScriptRoot\StreamPick.csproj" -Raw -Encoding UTF8)).Project.PropertyGroup.Version
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid application version.' }
if (Get-Command makensis.exe -ErrorAction SilentlyContinue) {
    makensis.exe /V2 /INPUTCHARSET UTF8 "/DVERSION=$version" "$PSScriptRoot\Setup.nsi"
} else {
    $homeWSL = (wsl.exe -- printenv HOME).Trim()
    $localNSIS = "$homeWSL/env/streampick-nsis/usr"
    wsl.exe -- test -x "$localNSIS/bin/makensis"
    if ($LASTEXITCODE -eq 0) {
        wsl.exe --cd "$PSScriptRoot" -- env "NSISDIR=$localNSIS/share/nsis" "$localNSIS/bin/makensis" -V2 -INPUTCHARSET UTF8 "-DVERSION=$version" Setup.nsi
    } else {
        wsl.exe --cd "$PSScriptRoot" -- makensis -V2 -INPUTCHARSET UTF8 "-DVERSION=$version" Setup.nsi
    }
}
if ($LASTEXITCODE -ne 0) { throw 'NSIS packaging failed.' }
