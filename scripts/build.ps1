<#
.SYNOPSIS
    Compiles the TradeRelay EAs with MetaEditor.

.DESCRIPTION
    Uses MetaEditor64.exe from the first MT5 terminal found on this PC, and that
    terminal's MQL5\Include folder for the standard library. The .ex5 files are
    written next to the sources in the EAs folder, ready for installer\install.ps1.

.PARAMETER MetaEditor
    Path to MetaEditor64.exe, if you want a particular one.
#>
param(
    [string]$MetaEditor
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$SourceDir = Join-Path $Root 'EAs'
$Sources = @('TradeRelay Sender.mq5', 'TradeRelay Receiver.mq5')

# Pairs each MT5 data folder with the MetaEditor in its install folder
function Find-MetaEditor {
    $terminalRoot = Join-Path $env:APPDATA 'MetaQuotes\Terminal'
    foreach ($dataFolder in Get-ChildItem $terminalRoot -Directory -ErrorAction SilentlyContinue) {
        $origin = Join-Path $dataFolder.FullName 'origin.txt'
        $include = Join-Path $dataFolder.FullName 'MQL5\Include\Trade\Trade.mqh'
        if (-not (Test-Path $origin) -or -not (Test-Path $include)) { continue }

        $installFolder = (Get-Content $origin -Encoding Unicode | Select-Object -First 1).Trim()
        $editor = Join-Path $installFolder 'MetaEditor64.exe'
        if (Test-Path $editor) {
            return [pscustomobject]@{ Editor = $editor; Mql5 = Join-Path $dataFolder.FullName 'MQL5' }
        }
    }
    return $null
}

$found = Find-MetaEditor
if ($MetaEditor) {
    $found = [pscustomobject]@{ Editor = $MetaEditor; Mql5 = if ($found) { $found.Mql5 } else { '' } }
}
if (-not $found -or -not $found.Mql5) {
    Write-Host 'Could not find MetaEditor64.exe with an MQL5 standard library. Install an MT5 terminal and start it once.' -ForegroundColor Red
    exit 1
}
Write-Host "Using $($found.Editor)"

# The settings code the EAs include is generated from their inputs. Without Node, the
# checked-in copy is used, which is fine unless the inputs have changed.
if (Get-Command node -ErrorAction SilentlyContinue) {
    node (Join-Path $Root 'app\scripts\generate-settings.mjs')
    if ($LASTEXITCODE -ne 0) {
        Write-Host 'Generating the settings code failed.' -ForegroundColor Red
        exit 1
    }
}

$errors = 0
foreach ($source in $Sources) {
    $path = Join-Path $SourceDir $source
    $log = Join-Path $env:TEMP ([IO.Path]::GetFileNameWithoutExtension($source) + '.log')
    Remove-Item $log -ErrorAction SilentlyContinue

    Start-Process -FilePath $found.Editor -ArgumentList "/compile:`"$path`"", "/inc:`"$($found.Mql5)`"", "/log:`"$log`"" -Wait

    $lines = @(Get-Content $log -Encoding Unicode | Where-Object { $_ -match 'error|warning|Result:' -and $_ -notmatch 'information:' })
    $result = $lines | Where-Object { $_ -match 'Result:' } | Select-Object -Last 1
    $failed = (-not $result) -or ($result -notmatch 'Result: 0 errors')
    if ($failed) { $errors++ }

    Write-Host ''
    Write-Host $source -ForegroundColor $(if ($failed) { 'Red' } else { 'Green' })
    $lines | ForEach-Object { Write-Host "  $_" }
}

Write-Host ''
if ($errors -gt 0) {
    Write-Host 'Build failed.' -ForegroundColor Red
    exit 1
}
Write-Host 'Build succeeded. Run "installer\Install TradeRelay.cmd", or install from the app after "npm run dist", to install.' -ForegroundColor Green
exit 0
