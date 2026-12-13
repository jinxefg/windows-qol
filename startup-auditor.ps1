<#
.SYNOPSIS
    Startup Auditor — lists everything that launches when you log in or boot, from
    all the places Windows hides them, and lets you turn any one off (or back on)
    reversibly. Safe by default: a plain run only REPORTS.

.DESCRIPTION
    Windows scatters "launch at startup" across several places. This gathers them all:
      * Registry Run / RunOnce keys  (HKCU + HKLM, plus 32-bit WOW6432Node)
      * Startup folders              (your own + the all-users one)
      * Scheduled tasks              (ones triggered At Log On / At Startup)

    For each it shows the NAME, what it actually RUNS, WHERE it lives, and whether it's
    currently ENABLED or already disabled.

    Turning things off is REVERSIBLE and non-destructive. For Run keys and Startup-folder
    items it writes the exact same enable/disable flag Task Manager uses
    (HKCU/HKLM ...\Explorer\StartupApproved\*) — your original command is left untouched,
    the item just shows as "Disabled" in Task Manager, and -Enable (or Task Manager) flips
    it straight back. Scheduled tasks use Disable-ScheduledTask / Enable-ScheduledTask.
    Nothing is ever deleted.

.PARAMETER Disable
    Turn OFF the startup entry whose name matches this (case-insensitive; a unique
    substring is enough). Reversible — see -Enable.

.PARAMETER Enable
    Turn a previously disabled entry back ON (same name-matching rules).

.PARAMETER Name
    Filter the report to entries whose name matches this (substring, case-insensitive).

.PARAMETER IncludeMicrosoftTasks
    Also list scheduled tasks under \Microsoft\ (Windows' own internals). Hidden by
    default because there are dozens and you almost never want to touch them.

.PARAMETER CsvPath
    Also write the full report (name, source, enabled, command) to this CSV.

.EXAMPLE
    .\startup-auditor.ps1
    List every startup entry with its status. Changes nothing.

.EXAMPLE
    .\startup-auditor.ps1 -Name Spotify
    Just the startup entries whose name mentions Spotify.

.EXAMPLE
    .\startup-auditor.ps1 -Disable "Spotify"
    Turn Spotify off at startup (reversible).

.EXAMPLE
    .\startup-auditor.ps1 -Enable "Spotify"
    Turn it back on.

.NOTES
    Author: Astraea  |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+

    Scope note: HKLM (all-users) Run keys and all-users / \Microsoft\ scheduled tasks
    need an ADMIN PowerShell to CHANGE. Reporting works without admin; the script tells
    you when an action needs elevation instead of failing silently.
#>

[CmdletBinding()]
param(
    [string] $Disable,
    [string] $Enable,
    [string] $Name,
    [switch] $IncludeMicrosoftTasks,
    [string] $CsvPath
)

# --- Where startup entries live ----------------------------------------------
# Registry Run/RunOnce locations, each tagged with the StartupApproved sub-key that
# holds its enable/disable flag (the same one Task Manager writes).
$RunKeys = @(
    @{ Label = 'HKCU Run';            Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run';                 Approved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    @{ Label = 'HKCU RunOnce';        Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce';             Approved = $null }
    @{ Label = 'HKLM Run';            Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run';                 Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run' }
    @{ Label = 'HKLM RunOnce';        Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce';             Approved = $null }
    @{ Label = 'HKLM Run (32-bit)';   Path = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run';     Approved = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32' }
)

# Startup folders. The per-user enable/disable flag lives under HKCU regardless of
# which folder the shortcut is in (that's where Task Manager records it for you).
$StartupFolders = @(
    @{ Label = 'Startup (user)';   Path = [Environment]::GetFolderPath('Startup') }
    @{ Label = 'Startup (common)'; Path = [Environment]::GetFolderPath('CommonStartup') }
)
$FolderApproved = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder'

# --- Helpers -----------------------------------------------------------------

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

# Read the StartupApproved flag for one value name. Returns $true when DISABLED.
# Task Manager stores a 12-byte blob; bit 0 of the first byte set => disabled.
function Test-ApprovedDisabled {
    param([string] $ApprovedKey, [string] $ValueName)
    if (-not $ApprovedKey -or -not (Test-Path $ApprovedKey)) { return $false }
    $prop = Get-ItemProperty -Path $ApprovedKey -Name $ValueName -ErrorAction SilentlyContinue
    if (-not $prop) { return $false }
    $bytes = $prop.$ValueName
    if ($bytes -and $bytes.Count -ge 1) { return (($bytes[0] -band 1) -ne 0) }
    return $false
}

# Flip a StartupApproved flag on (enabled) or off (disabled), creating the key if needed.
# Non-destructive: it never touches the actual Run value / shortcut, only the flag.
function Set-ApprovedState {
    param([string] $ApprovedKey, [string] $ValueName, [bool] $Disabled)
    if (-not (Test-Path $ApprovedKey)) { New-Item -Path $ApprovedKey -Force | Out-Null }
    # 12 bytes: first byte 03 = disabled, 02 = enabled; the rest is a timestamp we leave zero.
    $first = if ($Disabled) { [byte]0x03 } else { [byte]0x02 }
    $blob  = [byte[]]( @($first) + (New-Object byte[] 11) )
    New-ItemProperty -Path $ApprovedKey -Name $ValueName -PropertyType Binary -Value $blob -Force | Out-Null
}

# Collect every startup entry into a uniform shape we can report on and act on.
function Get-StartupEntries {
    $entries = @()

    # 1) Registry Run / RunOnce
    foreach ($rk in $RunKeys) {
        if (-not (Test-Path $rk.Path)) { continue }
        $props = Get-ItemProperty -Path $rk.Path -ErrorAction SilentlyContinue
        if (-not $props) { continue }
        foreach ($p in $props.PSObject.Properties) {
            if ($p.Name -like 'PS*') { continue }   # skip PSPath/PSProvider/etc.
            $entries += [pscustomobject]@{
                Name        = $p.Name
                Command     = [string]$p.Value
                Source      = $rk.Label
                Kind        = 'Registry'
                Enabled     = -not (Test-ApprovedDisabled $rk.Approved $p.Name)
                KeyPath     = $rk.Path
                ApprovedKey = $rk.Approved
                ValueName   = $p.Name
            }
        }
    }

    # 2) Startup folders (*.lnk and loose files)
    foreach ($sf in $StartupFolders) {
        if (-not $sf.Path -or -not (Test-Path $sf.Path)) { continue }
        $files = Get-ChildItem -LiteralPath $sf.Path -File -ErrorAction SilentlyContinue |
                 Where-Object { $_.Name -ne 'desktop.ini' }
        foreach ($f in $files) {
            $entries += [pscustomobject]@{
                Name        = $f.BaseName
                Command     = $f.FullName
                Source      = $sf.Label
                Kind        = 'Folder'
                Enabled     = -not (Test-ApprovedDisabled $FolderApproved $f.Name)
                KeyPath     = $null
                ApprovedKey = $FolderApproved
                ValueName   = $f.Name    # StartupFolder flags are keyed by the file name
            }
        }
    }

    # 3) Scheduled tasks triggered at log on / at startup
    $tasks = $null
    try { $tasks = Get-ScheduledTask -ErrorAction Stop } catch { $tasks = $null }
    foreach ($t in $tasks) {
        if (-not $IncludeMicrosoftTasks -and $t.TaskPath -like '\Microsoft\*') { continue }
        $isStartup = $false
        foreach ($trig in @($t.Triggers)) {
            $cls = $null
            try { $cls = $trig.CimClass.CimClassName } catch { $cls = $null }
            if ($cls -eq 'MSFT_TaskLogonTrigger' -or $cls -eq 'MSFT_TaskBootTrigger') { $isStartup = $true; break }
        }
        if (-not $isStartup) { continue }
        $cmd = (@($t.Actions) | ForEach-Object { (@($_.Execute, $_.Arguments) | Where-Object { $_ }) -join ' ' }) -join ' ; '
        $entries += [pscustomobject]@{
            Name        = $t.TaskName
            Command     = $cmd
            Source      = 'Task'
            Kind        = 'Task'
            Enabled     = ($t.State -ne 'Disabled')
            KeyPath     = $t.TaskPath
            ApprovedKey = $null
            ValueName   = $t.TaskName
        }
    }

    return $entries
}

# --- Act: turn one entry on or off -------------------------------------------

function Invoke-Toggle {
    param([object[]] $Entries, [string] $Match, [bool] $TurnOff)

    $hits = @($Entries | Where-Object { $_.Name -and $_.Name.ToLowerInvariant().Contains($Match.ToLowerInvariant()) })
    if ($hits.Count -eq 0) {
        Write-Host "No startup entry matches '$Match'. Run with no arguments to see the list." -ForegroundColor Red
        return
    }
    if ($hits.Count -gt 1) {
        Write-Host "'$Match' matches more than one entry — be more specific:" -ForegroundColor Yellow
        $hits | ForEach-Object { Write-Host ("   - {0}   [{1}]" -f $_.Name, $_.Source) -ForegroundColor Gray }
        return
    }

    $e      = $hits[0]
    $verb   = if ($TurnOff) { 'Disable' } else { 'Enable' }
    # HKLM (all-users) registry edits clearly need elevation; catch that up front with a
    # friendly message. Task edits can also need admin — we let those attempt and report
    # any access error rather than guess the task's scope.
    if (($e.Source -like 'HKLM*') -and -not (Test-IsAdmin)) {
        Write-Host "$verb '$($e.Name)' [$($e.Source)] needs an ADMIN PowerShell. Re-run elevated." -ForegroundColor Red
        return
    }

    try {
        switch ($e.Kind) {
            'Task' {
                if ($TurnOff) { Disable-ScheduledTask -TaskName $e.Name -TaskPath $e.KeyPath -ErrorAction Stop | Out-Null }
                else          { Enable-ScheduledTask  -TaskName $e.Name -TaskPath $e.KeyPath -ErrorAction Stop | Out-Null }
            }
            default {
                # Registry Run + Startup folder both go through StartupApproved.
                if (-not $e.ApprovedKey) {
                    Write-Host "Can't toggle '$($e.Name)' [$($e.Source)] — no enable/disable flag for this source." -ForegroundColor Yellow
                    return
                }
                Set-ApprovedState -ApprovedKey $e.ApprovedKey -ValueName $e.ValueName -Disabled:$TurnOff
            }
        }
        $state = if ($TurnOff) { 'OFF' } else { 'ON' }
        Write-Host "Startup entry '$($e.Name)' [$($e.Source)] -> $state" -ForegroundColor Green
        if ($TurnOff) { Write-Host "  (reversible: -Enable `"$($e.Name)`", or flip it in Task Manager > Startup)" -ForegroundColor DarkGray }
    } catch {
        Write-Host "Couldn't $verb '$($e.Name)': $($_.Exception.Message)" -ForegroundColor Red
    }
}

# --- Run ---------------------------------------------------------------------

$all = Get-StartupEntries

if ($Disable) { Invoke-Toggle -Entries $all -Match $Disable -TurnOff $true;  Write-Host ""; return }
if ($Enable)  { Invoke-Toggle -Entries $all -Match $Enable  -TurnOff $false; Write-Host ""; return }

# Report mode
$view = $all
if ($Name) { $view = @($all | Where-Object { $_.Name -and $_.Name.ToLowerInvariant().Contains($Name.ToLowerInvariant()) }) }

Write-Host ""
Write-Host "Startup Auditor" -ForegroundColor Cyan
$taskNote = if ($IncludeMicrosoftTasks) { 'incl. Microsoft tasks' } else { 'Microsoft tasks hidden (-IncludeMicrosoftTasks to show)' }
Write-Host "Scanning Run keys + Startup folders + logon/boot tasks  ($taskNote)" -ForegroundColor DarkGray
if (-not (Test-IsAdmin)) { Write-Host "Not elevated: HKLM / all-users entries are listed but can only be CHANGED from an admin PowerShell." -ForegroundColor DarkGray }
Write-Host ("-" * 72)

if ($view.Count -eq 0) {
    Write-Host "  (nothing matched)" -ForegroundColor DarkGray
} else {
    foreach ($grp in ($view | Group-Object Source)) {
        Write-Host ""
        Write-Host ("[{0}]" -f $grp.Name) -ForegroundColor Cyan
        foreach ($e in ($grp.Group | Sort-Object Name)) {
            $tag   = if ($e.Enabled) { 'ON ' } else { 'off' }
            $color = if ($e.Enabled) { 'Green' } else { 'DarkGray' }
            Write-Host ("  [{0}] {1}" -f $tag, $e.Name) -ForegroundColor $color
            if ($e.Command) {
                $cmd = if ($e.Command.Length -gt 90) { $e.Command.Substring(0, 87) + '...' } else { $e.Command }
                Write-Host ("        {0}" -f $cmd) -ForegroundColor DarkGray
            }
        }
    }
}

Write-Host ""
Write-Host ("-" * 72)
$on  = @($view | Where-Object { $_.Enabled }).Count
$off = @($view | Where-Object { -not $_.Enabled }).Count
Write-Host ("Total: {0}   enabled: {1}   disabled: {2}" -f $view.Count, $on, $off) -ForegroundColor Cyan
Write-Host "Turn one off:  .\startup-auditor.ps1 -Disable `"<name>`"   (reversible)" -ForegroundColor Yellow

if ($CsvPath) {
    $view | Select-Object Name, Source, Enabled, Command | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
    Write-Host "CSV written: $CsvPath" -ForegroundColor DarkGray
}
Write-Host ""
