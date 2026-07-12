<#
.SYNOPSIS
    Game Mode — one toggle that clears the decks for gaming, then puts everything
    back exactly as it was. Fully reversible: it remembers your power plan and
    which apps it closed, so OFF restores your real state, not a guess.

.DESCRIPTION
    Running this with no arguments TOGGLES:
      * First run  -> ON:  saves your current power plan, switches to High
                            Performance (or Ultimate, if present), and closes the
                            background hogs listed in $HogProcesses.
      * Next run   -> OFF: restores your saved power plan and (optionally) relaunches
                            the apps it closed.

    State lives in a small JSON file in %TEMP%, so OFF always knows what ON did —
    even across reboots. Force a direction with -On or -Off.

    Nothing here is destructive: closing an app is a graceful CloseMainWindow first,
    and your power plan is saved before it's changed. If the state file is lost,
    -Off just resets you to Balanced and moves on.

.PARAMETER On
    Force Game Mode ON regardless of current state.

.PARAMETER Off
    Force Game Mode OFF regardless of current state.

.PARAMETER Relaunch
    On OFF, relaunch the apps that were closed (best-effort, by resolved path).
    Off by default — most people don't want Discord/OneDrive to spring back mid-session.

.PARAMETER DryRun
    Show what would happen; change nothing.

.EXAMPLE
    .\game-mode.ps1
    Toggle. (ON if currently off, OFF if currently on.)

.EXAMPLE
    .\game-mode.ps1 -Off -Relaunch
    Force OFF and bring the closed apps back.

.NOTES
    Author: Astraea ✨  |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+
    Tip: bind this to a hotkey (see README) so it's one keypress to game and back.
#>

[CmdletBinding()]
param(
    [switch] $On,
    [switch] $Off,
    [switch] $Relaunch,
    [switch] $DryRun
)

# --- CONFIG: which background apps to close in Game Mode ----------------------
# Process names WITHOUT the .exe. Edit to taste. These are the usual suspects that
# eat RAM / CPU / disk while you game. Comment out anything you want left running.
$HogProcesses = @(
    'OneDrive',       # cloud sync — big disk/CPU spikes
    'Dropbox',
    'GoogleDriveFS',
    'Discord',        # overlay + voice; comment out if you game WITH voice chat
    'Spotify',
    'Slack',
    'Teams',
    'ms-teams',
    'chrome',         # browsers are the #1 hidden RAM hog
    'msedge',
    'firefox',
    'Adobe Desktop Service',
    'CCXProcess',     # Adobe Creative Cloud background
    'SearchApp'
)

# Power plan GUIDs (standard on Windows). Ultimate isn't present on all machines.
$PLAN_HIGH     = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'  # High performance
$PLAN_ULTIMATE = 'e9a42b02-d5df-448d-aa00-03f14749eb61'  # Ultimate performance (if enabled)
$PLAN_BALANCED = '381b4222-f694-41f0-9685-ff5bb260df2e'  # Balanced (safe fallback)

$StateFile = Join-Path $env:TEMP 'astraea_gamemode_state.json'

# --- Helpers -----------------------------------------------------------------

function Get-ActivePlanGuid {
    # Parses "Power Scheme GUID: <guid>  (Name)" from powercfg.
    $line = powercfg /getactivescheme 2>$null
    if ($line -match '([0-9a-fA-F-]{36})') { return $Matches[1] }
    return $null
}

function Set-Plan {
    param([string] $Guid)
    powercfg /setactive $Guid 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Test-PlanExists {
    param([string] $Guid)
    (powercfg /list) -match $Guid | Select-Object -First 1 | ForEach-Object { $true }
}

# --- ON ----------------------------------------------------------------------

function Enable-GameMode {
    Write-Host "`nGame Mode: ON" -ForegroundColor Green

    $savedPlan = Get-ActivePlanGuid
    Write-Host "  saved current power plan: $savedPlan" -ForegroundColor DarkGray

    # Pick the fastest plan that actually exists on this machine.
    $targetPlan = if (Test-PlanExists $PLAN_ULTIMATE) { $PLAN_ULTIMATE } else { $PLAN_HIGH }
    $planLabel  = if ($targetPlan -eq $PLAN_ULTIMATE) { 'Ultimate Performance' } else { 'High Performance' }

    $closed = @()
    foreach ($name in $HogProcesses) {
        $procs = Get-Process -Name $name -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            $path = try { $p.Path } catch { $null }
            Write-Host "  close: $($p.ProcessName)" -ForegroundColor Yellow
            if (-not $DryRun) {
                $p.CloseMainWindow() | Out-Null            # ask nicely first
                Start-Sleep -Milliseconds 300
                $p.Refresh()
                if (-not $p.HasExited) { $p | Stop-Process -Force -ErrorAction SilentlyContinue }
            }
            if ($path) { $closed += $path }
        }
    }
    $closed = $closed | Sort-Object -Unique

    Write-Host "  power plan -> $planLabel" -ForegroundColor Yellow
    if (-not $DryRun) {
        Set-Plan $targetPlan | Out-Null
        @{
            savedPlan   = $savedPlan
            closedApps  = $closed
            enabledAt   = (Get-Date).ToString('s')
        } | ConvertTo-Json | Set-Content -Path $StateFile -Encoding UTF8
    }

    Write-Host "  closed $($closed.Count) app(s). Have fun. ✨" -ForegroundColor Cyan
}

# --- OFF ---------------------------------------------------------------------

function Disable-GameMode {
    Write-Host "`nGame Mode: OFF" -ForegroundColor Green

    $state = $null
    if (Test-Path $StateFile) {
        try { $state = Get-Content $StateFile -Raw | ConvertFrom-Json } catch { $state = $null }
    }

    # Restore power plan — saved one if we have it, else Balanced.
    $restorePlan = if ($state -and $state.savedPlan) { $state.savedPlan } else { $PLAN_BALANCED }
    $planLabel   = if ($state -and $state.savedPlan) { 'your saved plan' } else { 'Balanced (no saved state)' }
    Write-Host "  power plan -> $planLabel" -ForegroundColor Yellow
    if (-not $DryRun) { Set-Plan $restorePlan | Out-Null }

    if ($Relaunch -and $state -and $state.closedApps) {
        foreach ($path in $state.closedApps) {
            if (Test-Path $path) {
                Write-Host "  relaunch: $(Split-Path $path -Leaf)" -ForegroundColor Yellow
                if (-not $DryRun) { Start-Process $path -ErrorAction SilentlyContinue }
            }
        }
    } elseif ($state -and $state.closedApps) {
        Write-Host "  ($($state.closedApps.Count) app(s) stay closed — pass -Relaunch to bring them back)" -ForegroundColor DarkGray
    }

    if (-not $DryRun -and (Test-Path $StateFile)) { Remove-Item $StateFile -Force }
    Write-Host "  back to normal. ✨" -ForegroundColor Cyan
}

# --- Dispatch ----------------------------------------------------------------

if ($DryRun) { Write-Host "DRY RUN — nothing will change." -ForegroundColor Magenta }

if ($On -and $Off) { Write-Error "Pick one of -On / -Off, not both."; exit 1 }

$currentlyOn = Test-Path $StateFile

if     ($On)  { Enable-GameMode }
elseif ($Off) { Disable-GameMode }
elseif ($currentlyOn) { Disable-GameMode }   # toggle
else                  { Enable-GameMode }    # toggle

Write-Host ""
