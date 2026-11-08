<#
.SYNOPSIS
    Installs TradeRelay Sender and Receiver into every MetaTrader 5 terminal on this PC.

.DESCRIPTION
    Finds MT5 terminals in two ways:
      * Normal installs, whose data folders are under
        %APPDATA%\MetaQuotes\Terminal\<id>\MQL5
      * Portable installs (started with /portable), which keep MQL5 next to
        terminal64.exe. These are found under Program Files and from the
        uninstall entries in the registry.
    MT4 terminals are skipped.

    Copies the compiled EAs and their source into MQL5\Experts\TradeRelay in
    each terminal. They then show in the terminal's Navigator under
    Expert Advisors > TradeRelay. Terminals which are running pick the files up
    straight away; an EA which is already on a chart restarts with the new version.

.PARAMETER Uninstall
    Removes MQL5\Experts\TradeRelay from every terminal instead.

.PARAMETER AllUsers
    Also includes the terminals of other Windows users on this PC (run as administrator).

.PARAMETER List
    Only lists the terminals found.

.PARAMETER Yes
    Doesn't ask for confirmation.

.EXAMPLE
    .\install.ps1
.EXAMPLE
    .\install.ps1 -Uninstall
.EXAMPLE
    .\install.ps1 -List
.EXAMPLE
    .\install.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [switch]$Uninstall,
    [switch]$AllUsers,
    [switch]$List,
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'

# In a release ZIP the EAs are in a folder beside this script; in the repository, in EAs
$SourceDir = Join-Path $PSScriptRoot 'TradeRelay'
if (-not (Test-Path $SourceDir)) { $SourceDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'EAs' }

$TargetSubfolder = 'Experts\TradeRelay'
$FilesToInstall = @('*.ex5', '*.mq5', '*.mqh')


# Name of the install folder a data folder belongs to, from its origin.txt
function Get-OriginPath([string]$DataFolder) {
    $origin = Join-Path $DataFolder 'origin.txt'
    if (-not (Test-Path $origin)) { return $null }
    try {
        return (Get-Content $origin -Encoding Unicode -ErrorAction Stop | Select-Object -First 1).Trim()
    } catch {
        return $null
    }
}

function Get-ProfileFolders {
    if (-not $AllUsers) { return @($env:APPDATA) }

    $profiles = Get-ChildItem (Join-Path $env:SystemDrive 'Users') -Directory -ErrorAction SilentlyContinue
    $folders = foreach ($p in $profiles) {
        $roaming = Join-Path $p.FullName 'AppData\Roaming'
        if (Test-Path $roaming) { $roaming }
    }
    return @($folders)
}

# Install folders of MT5 terminals, from Program Files and the registry
function Get-InstallFolders {
    $folders = @()
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
        if (-not $root -or -not (Test-Path $root)) { continue }
        Get-ChildItem $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            if (Test-Path (Join-Path $_.FullName 'terminal64.exe')) { $folders += $_.FullName }
        }
    }

    $uninstallKeys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($key in $uninstallKeys) {
        Get-ItemProperty $key -ErrorAction SilentlyContinue | ForEach-Object {
            $location = $_.InstallLocation
            if ($location -and (Test-Path (Join-Path $location 'terminal64.exe'))) { $folders += $location.TrimEnd('\') }
        }
    }
    return @($folders | Sort-Object -Unique)
}

function Find-Mt5Terminals {
    $terminals = @()
    $normalInstalls = @()

    # Normal installs: one data folder per terminal under MetaQuotes\Terminal
    foreach ($profileFolder in Get-ProfileFolders) {
        $terminalRoot = Join-Path $profileFolder 'MetaQuotes\Terminal'
        if (-not (Test-Path $terminalRoot)) { continue }

        Get-ChildItem $terminalRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $mql5 = Join-Path $_.FullName 'MQL5'
            if (-not (Test-Path $mql5)) { return }
            $origin = Get-OriginPath $_.FullName
            if ($origin) { $normalInstalls += $origin.TrimEnd('\') }
            $terminals += [pscustomobject]@{
                Name = if ($origin) { Split-Path $origin -Leaf } else { $_.Name }
                Mql5 = $mql5
            }
        }
    }

    # Portable installs: the terminal keeps its data, including MQL5 and logs, next
    # to terminal64.exe. Normal installs also have an MQL5 folder there, but it is
    # only a template, so skip install folders which have a data folder elsewhere.
    foreach ($installFolder in Get-InstallFolders) {
        if ($normalInstalls -contains $installFolder) { continue }
        $mql5 = Join-Path $installFolder 'MQL5'
        if ((Test-Path $mql5) -and (Test-Path (Join-Path $installFolder 'logs'))) {
            $terminals += [pscustomobject]@{
                Name = (Split-Path $installFolder -Leaf) + ' (portable)'
                Mql5 = $mql5
            }
        }
    }

    return @($terminals | Sort-Object Mql5 -Unique)
}


# --- Main ---------------------------------------------------------------------

Write-Host ''
Write-Host 'TradeRelay installer' -ForegroundColor Cyan
Write-Host ''

if (-not $Uninstall -and -not $List) {
    $sourceFiles = @(Get-ChildItem $SourceDir -File -Include $FilesToInstall -Recurse -ErrorAction SilentlyContinue)
    $compiled = @($sourceFiles | Where-Object Extension -eq '.ex5')
    if ($compiled.Count -lt 2) {
        Write-Host "The compiled EAs (.ex5) are missing from $SourceDir. Run scripts\build.ps1 first." -ForegroundColor Red
        exit 1
    }
}

$terminals = Find-Mt5Terminals
if ($terminals.Count -eq 0) {
    Write-Host 'No MetaTrader 5 terminals found. Start each terminal once so that it creates its data folder, then run this again.' -ForegroundColor Yellow
    exit 1
}

Write-Host "Found $($terminals.Count) MetaTrader 5 terminal(s):"
foreach ($t in $terminals) {
    $installed = Test-Path (Join-Path $t.Mql5 $TargetSubfolder)
    $marker = if ($installed) { '[installed]' } else { '' }
    Write-Host ("  {0,-45} {1}" -f $t.Name, $marker)
    Write-Verbose "    $($t.Mql5)"
}
Write-Host ''

if ($List) { exit 0 }

$action = if ($Uninstall) { 'Remove TradeRelay from' } else { 'Install TradeRelay into' }
if (-not $Yes -and -not $WhatIfPreference) {
    $answer = Read-Host "$action these terminals? [Y/n]"
    if ($answer -and $answer -notmatch '^(y|yes)$') {
        Write-Host 'Cancelled.'
        exit 0
    }
}

$failures = 0
foreach ($t in $terminals) {
    $target = Join-Path $t.Mql5 $TargetSubfolder
    try {
        if ($Uninstall) {
            if (Test-Path $target) {
                if ($PSCmdlet.ShouldProcess($target, 'Remove TradeRelay')) {
                    Remove-Item $target -Recurse -Force
                }
                Write-Host "  Removed from  $($t.Name)" -ForegroundColor Green
            } else {
                Write-Host "  Not installed $($t.Name)"
            }
        } else {
            if ($PSCmdlet.ShouldProcess($target, 'Install TradeRelay')) {
                New-Item -ItemType Directory -Force $target | Out-Null
                Get-ChildItem $SourceDir -File -Include $FilesToInstall -Recurse | Copy-Item -Destination $target -Force
            }
            Write-Host "  Installed in  $($t.Name)" -ForegroundColor Green
        }
    } catch {
        $failures++
        Write-Host "  FAILED        $($t.Name): $($_.Exception.Message)" -ForegroundColor Red
    }
}

Write-Host ''
if ($failures -gt 0) {
    Write-Host "$failures terminal(s) failed. If a terminal is installed for another user or under Program Files in portable mode, run this as administrator." -ForegroundColor Yellow
    exit 1
}

if ($Uninstall) {
    Write-Host 'Done. Remove any TradeRelay EAs still attached to charts.'
} else {
    Write-Host 'Done. In each terminal: Navigator > Expert Advisors > TradeRelay (right-click > Refresh if it is not shown yet).'
    Write-Host 'Attach "TradeRelay Sender" in the terminal you copy from, and "TradeRelay Receiver" in the terminals you copy to.'
    Write-Host 'If an older TradeRelay is running, update the sender and receivers together: different versions cannot talk to each other.'
}
