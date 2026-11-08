<#
.SYNOPSIS
    Builds the app's installer and a ZIP of the EAs, and publishes them as a GitHub release.

.DESCRIPTION
    The version comes from "#property version" in the two EAs, which must match
    each other and TR_VERSION in TradeRelayCommon.mqh, and the release is tagged
    v<version>, e.g. v2.10. For a new release, raise all three, commit and push,
    then run this.

    The main download is TradeRelay-Setup.exe, the desktop app's installer. It holds
    the compiled EAs, and needs "npm install" to have been run in the app folder.

    The ZIP beside it installs only the EAs on another PC: the compiled EAs and
    their source, install.ps1, the Install/Uninstall launchers and the README.
    It also holds TradeRelay Receiver.algo, the cTrader receiver, which is a release
    asset of its own as well.

.PARAMETER Draft
    Creates the release as a draft, to check on GitHub before publishing.

.PARAMETER PackageOnly
    Builds the ZIP in releases\ and TradeRelay-Setup.exe, without publishing them.
#>
param(
    [switch]$Draft,
    [switch]$PackageOnly
)

# Native commands (git, gh) write to stderr in normal use, which 'Stop' would turn
# into errors in Windows PowerShell, so failures are checked explicitly instead.
$ErrorActionPreference = 'Continue'
$Root = Split-Path $PSScriptRoot -Parent
Set-Location $Root

function Fail([string]$Message) {
    Write-Host $Message -ForegroundColor Red
    exit 1
}

function Get-EaVersion([string]$Path) {
    $match = Select-String -Path $Path -Pattern '#property\s+version\s+"([^"]+)"' | Select-Object -First 1
    if (-not $match) { Fail "No #property version in $Path" }
    return $match.Matches[0].Groups[1].Value
}

function Test-ReleaseExists([string]$Tag) {
    gh release view $Tag --json tagName 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

$senderVersion = Get-EaVersion 'EAs\TradeRelay Sender.mq5'
$receiverVersion = Get-EaVersion 'EAs\TradeRelay Receiver.mq5'
if ($senderVersion -ne $receiverVersion) {
    Fail "The sender ($senderVersion) and receiver ($receiverVersion) have different versions. Give both the same #property version."
}
$version = $senderVersion
$commonVersion = (Select-String -Path 'EAs\TradeRelayCommon.mqh' -Pattern '#define\s+TR_VERSION\s+"([^"]+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
if ($commonVersion -ne $version) {
    Fail "TR_VERSION in TradeRelayCommon.mqh ($commonVersion) doesn't match the EAs' #property version ($version)."
}
$ctraderVersion = (Select-String -Path 'cTrader\Core\Protocol.cs' -Pattern 'TR_VERSION\s*=\s*"([^"]+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
if ($ctraderVersion -ne $version) {
    Fail "TR_VERSION in cTrader\Core\Protocol.cs ($ctraderVersion) doesn't match the EAs' #property version ($version)."
}
$tag = "v$version"
$name = "TradeRelay-$tag"
Write-Host "TradeRelay $version" -ForegroundColor Cyan

# The release must be made from code that is on GitHub
$commit = (git rev-parse HEAD).Trim()
if (-not $PackageOnly) {
    if (git status --porcelain) { Fail 'There are uncommitted changes. Commit and push them first.' }
    git fetch --quiet origin 2>&1 | Out-Null
    $remoteCommit = (git rev-parse '@{u}' 2>&1 | Out-String).Trim()
    if ($commit -ne $remoteCommit) { Fail 'This commit is not on GitHub yet. Push it first.' }
    if (Test-ReleaseExists $tag) { Fail "Release $tag already exists. Raise #property version in both EAs for a new release." }
}

# Build
& (Join-Path $PSScriptRoot 'build.ps1')
if ($LASTEXITCODE -ne 0) { Fail 'Build failed.' }

# Package: releases\TradeRelay-vX\..., zipped with the folder at the top level. Inside
# the ZIP everything sits together, with the EAs in a folder called TradeRelay.
$releases = Join-Path $Root 'releases'
$stage = Join-Path $releases $name
$zip = Join-Path $releases "$name.zip"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
Remove-Item $zip -ErrorAction SilentlyContinue

New-Item -ItemType Directory -Force (Join-Path $stage 'TradeRelay') | Out-Null
Copy-Item -Path 'EAs\*' -Include '*.ex5', '*.mq5', '*.mqh' -Destination (Join-Path $stage 'TradeRelay') -ErrorAction Stop
Copy-Item -Path 'installer\install.ps1', 'installer\Install TradeRelay.cmd', 'installer\Uninstall TradeRelay.cmd', 'README.md' -Destination $stage -ErrorAction Stop
$algo = Join-Path $Root 'EAs\TradeRelay Receiver.algo'
Copy-Item -Path $algo -Destination $stage -ErrorAction Stop

# Windows line endings for the scripts, whatever git checked out
Get-ChildItem $stage -Recurse -Include '*.cmd', '*.ps1' | ForEach-Object {
    $text = [IO.File]::ReadAllText($_.FullName) -replace "`r?`n", "`r`n"
    [IO.File]::WriteAllText($_.FullName, $text, (New-Object Text.UTF8Encoding $false))
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)
$hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToLower()

Write-Host ''
Write-Host "Packaged $zip"
Get-ChildItem $stage -Recurse -File | ForEach-Object { Write-Host ('  ' + $_.FullName.Substring($stage.Length + 1)) }
Write-Host "  SHA-256 $hash"

# The desktop app, built with the EAs just compiled and this release's version
$appFolder = Join-Path $Root 'app'
if (-not (Test-Path (Join-Path $appFolder 'node_modules'))) { Fail 'Run "npm install" in the app folder first.' }
Push-Location $appFolder
npm run build
$appBuilt = ($LASTEXITCODE -eq 0)
if ($appBuilt) {
    npx electron-builder --win "-c.extraMetadata.version=$version.0"
    $appBuilt = ($LASTEXITCODE -eq 0)
}

# Also keep the copy at the top of the folder up to date. It isn't what gets published,
# so if it can't be replaced because it's in use, the release can still go ahead.
if ($appBuilt) { node scripts/copy-exe.mjs }
Pop-Location
if (-not $appBuilt) { Fail 'Building the desktop app failed.' }

$appExe = Join-Path $appFolder 'release\TradeRelay-Setup.exe'
if (-not (Test-Path $appExe)) { Fail "TradeRelay-Setup.exe isn't at $appExe" }
$appHash = (Get-FileHash $appExe -Algorithm SHA256).Hash.ToLower()
Write-Host "Packaged $appExe"
Write-Host "  SHA-256 $appHash"
$algoHash = (Get-FileHash $algo -Algorithm SHA256).Hash.ToLower()

# GitHub turns the spaces in an asset's name into dots, so that's the name people download
$algoAsset = (Split-Path $algo -Leaf) -replace ' ', '.'

if ($PackageOnly) { exit 0 }

# Publish
$notes = @"
## Desktop app

Download **TradeRelay-Setup.exe** below and double-click it. It installs without asking for administrator rights and opens TradeRelay. From then on, open it from the Start Menu or your desktop, and remove it from Windows' **Installed apps** if you no longer want it.

TradeRelay finds your MT5 terminals, installs the EAs into them, and lets you connect accounts and change settings in one place.

Windows may warn that the installer comes from an unknown publisher, as it isn't code-signed. Choose **More info**, then **Run anyway**.

SHA-256 of TradeRelay-Setup.exe: ``$appHash``

## cTrader

To copy MT5 trades to a cTrader account, click **Add cTrader account** in the app, or download **$algoAsset** below and double-click it. cTrader adds it to its cBots. Start it on a chart in the cTrader account, allow it full access when cTrader asks, and connect it in the app. cTrader has to stay open while it copies.

SHA-256 of ${algoAsset}: ``$algoHash``

## Install only the EAs, without the app

1. Download **$name.zip** below and extract it.
2. Double-click **Install TradeRelay.cmd**. It installs into every MetaTrader 5 terminal on the PC; start each terminal at least once first.
3. In each terminal, open **Navigator > Expert Advisors > TradeRelay**. Attach **TradeRelay Sender** where you copy from and **TradeRelay Receiver** where you copy to.

If Windows blocks the files, right-click the ZIP, choose **Properties**, tick **Unblock**, then extract it again.

To remove TradeRelay, double-click **Uninstall TradeRelay.cmd**.

Run the same release for the sender and every receiver: different versions can't talk to each other. Test on a demo account before trading live.

SHA-256 of ${name}.zip: ``$hash``
"@
$notesFile = Join-Path $releases "$name-notes.md"
[IO.File]::WriteAllText($notesFile, $notes, (New-Object Text.UTF8Encoding $false))

$arguments = @('release', 'create', $tag, $appExe, $zip, $algo, '--title', "TradeRelay $version", '--notes-file', $notesFile, '--target', $commit)
if ($Draft) { $arguments += '--draft' }
gh @arguments
if ($LASTEXITCODE -ne 0) { Fail 'Publishing the release failed.' }

Write-Host ''
Write-Host "Released $tag" -ForegroundColor Green
