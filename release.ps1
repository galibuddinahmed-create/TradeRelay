<#
.SYNOPSIS
    Builds TradeRelay, packages it as a ZIP and publishes it as a GitHub release.

.DESCRIPTION
    The version comes from "#property version" in the two EAs, which must match
    each other and TR_VERSION in TradeRelayCommon.mqh, and the release is tagged
    v<version>, e.g. v2.10. For a new release, raise all three, commit and push,
    then run this.

    The ZIP holds everything needed to install on another PC: the compiled EAs
    and their source, install.ps1, the Install/Uninstall launchers and the README.

.PARAMETER Draft
    Creates the release as a draft, to check on GitHub before publishing.

.PARAMETER PackageOnly
    Builds the ZIP in dist\ without publishing it.
#>
param(
    [switch]$Draft,
    [switch]$PackageOnly
)

# Native commands (git, gh) write to stderr in normal use, which 'Stop' would turn
# into errors in Windows PowerShell, so failures are checked explicitly instead.
$ErrorActionPreference = 'Continue'
Set-Location $PSScriptRoot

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

$senderVersion = Get-EaVersion 'TradeRelay\TradeRelay Sender.mq5'
$receiverVersion = Get-EaVersion 'TradeRelay\TradeRelay Receiver.mq5'
if ($senderVersion -ne $receiverVersion) {
    Fail "The sender ($senderVersion) and receiver ($receiverVersion) have different versions. Give both the same #property version."
}
$version = $senderVersion
$commonVersion = (Select-String -Path 'TradeRelay\TradeRelayCommon.mqh' -Pattern '#define\s+TR_VERSION\s+"([^"]+)"' | Select-Object -First 1).Matches[0].Groups[1].Value
if ($commonVersion -ne $version) {
    Fail "TR_VERSION in TradeRelayCommon.mqh ($commonVersion) doesn't match the EAs' #property version ($version)."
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

# Package: dist\TradeRelay-vX\..., zipped with the folder at the top level
$dist = Join-Path $PSScriptRoot 'dist'
$stage = Join-Path $dist $name
$zip = Join-Path $dist "$name.zip"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
Remove-Item $zip -ErrorAction SilentlyContinue

New-Item -ItemType Directory -Force (Join-Path $stage 'TradeRelay') | Out-Null
Copy-Item -Path 'TradeRelay\*' -Include '*.ex5', '*.mq5', '*.mqh' -Destination (Join-Path $stage 'TradeRelay') -ErrorAction Stop
Copy-Item -Path 'install.ps1', 'Install TradeRelay.cmd', 'Uninstall TradeRelay.cmd', 'README.md' -Destination $stage -ErrorAction Stop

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

if ($PackageOnly) { exit 0 }

# Publish
$notes = @"
## Install

1. Download **$name.zip** below and extract it.
2. Double-click **Install TradeRelay.cmd**. It installs into every MetaTrader 5 terminal on the PC; start each terminal at least once first.
3. In each terminal, open **Navigator > Expert Advisors > TradeRelay**. Attach **TradeRelay Sender** where you copy from and **TradeRelay Receiver** where you copy to.

If Windows blocks the files, right-click the ZIP, choose **Properties**, tick **Unblock**, then extract it again.

To remove TradeRelay, double-click **Uninstall TradeRelay.cmd**.

Run the same release for the sender and every receiver: different versions can't talk to each other. Test on a demo account before trading live.

SHA-256 of ${name}.zip: ``$hash``
"@
$notesFile = Join-Path $dist "$name-notes.md"
[IO.File]::WriteAllText($notesFile, $notes, (New-Object Text.UTF8Encoding $false))

$arguments = @('release', 'create', $tag, $zip, '--title', "TradeRelay $version", '--notes-file', $notesFile, '--target', $commit)
if ($Draft) { $arguments += '--draft' }
gh @arguments
if ($LASTEXITCODE -ne 0) { Fail 'Publishing the release failed.' }

Write-Host ''
Write-Host "Released $tag" -ForegroundColor Green
