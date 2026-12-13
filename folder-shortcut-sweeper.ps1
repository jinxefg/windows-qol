<#
.SYNOPSIS
    Empty-Folder & Broken-Shortcut Sweeper — clears the litter that uninstalls and
    cleanups leave behind: dead .lnk shortcuts that point at nothing, and folders
    that have gone completely empty. Safe by default: a plain run only REPORTS, and
    -Apply removes to the Recycle Bin (recoverable), never a permanent delete.

.DESCRIPTION
    Two sweeps in one pass (run either alone with -NoShortcuts / -NoEmptyFolders):

      BROKEN SHORTCUTS — a .lnk whose target file no longer exists (the classic
        leftover after you uninstall a program). Only flagged when the target is a
        real local path that's missing; shortcuts with no target (Store/MSI apps),
        or ones pointing at a network path we can't verify, are left alone.

      EMPTY FOLDERS — a folder with no files anywhere inside it (nested empty
        sub-folders don't count as content). It reports the TOP of each empty tree,
        so one line covers a whole empty branch.

    Default run is a REPORT — it lists what it *would* remove and touches nothing.
    Add -Apply to send those items to the Recycle Bin.

    Safe scope by default: Desktop, Downloads, Documents, and your Start Menu
    shortcuts — the places this junk actually collects. Point it elsewhere with -Path.
    Hidden/system folders and app-data locations (AppData, Windows, $Recycle.Bin,
    .git, node_modules) are skipped so nothing an app depends on gets swept.

.PARAMETER Path
    One or more folders to sweep. Defaults to a safe clutter set (see above).
    Applies to the empty-folder sweep; the shortcut sweep adds your Start Menu too.

.PARAMETER Apply
    Actually send the found items to the Recycle Bin. Without it, report only.

.PARAMETER NoShortcuts
    Skip the broken-shortcut sweep.

.PARAMETER NoEmptyFolders
    Skip the empty-folder sweep.

.PARAMETER IncludeHidden
    Also consider hidden/system folders and shortcuts (off by default).

.PARAMETER IgnoreJunk
    Treat a folder whose ONLY files are leftovers (desktop.ini, Thumbs.db, .DS_Store)
    as empty. Off by default, so such folders are kept unless you opt in.

.EXAMPLE
    .\folder-shortcut-sweeper.ps1
    Report dead shortcuts + empty folders across the default clutter set. Changes nothing.

.EXAMPLE
    .\folder-shortcut-sweeper.ps1 -Apply
    Send them all to the Recycle Bin.

.EXAMPLE
    .\folder-shortcut-sweeper.ps1 -Path "D:\" -NoShortcuts -Apply
    Only sweep empty folders, on the D: drive.

.EXAMPLE
    .\folder-shortcut-sweeper.ps1 -NoEmptyFolders
    Only hunt broken shortcuts (Desktop + Downloads + Start Menu). Report only.

.NOTES
    Author: Astraea  |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+
#>

[CmdletBinding()]
param(
    [string[]] $Path,
    [switch]   $Apply,
    [switch]   $NoShortcuts,
    [switch]   $NoEmptyFolders,
    [switch]   $IncludeHidden,
    [switch]   $IgnoreJunk
)

# --- Defaults ----------------------------------------------------------------
$up = $env:USERPROFILE
if (-not $Path -or $Path.Count -eq 0) {
    $Path = @(
        (Join-Path $up 'Desktop'),
        (Join-Path $up 'Downloads'),
        (Join-Path $up 'Documents')
    )
}
# Shortcut sweep also covers the two Start Menu trees — that's where dead .lnks pile up.
$shortcutRoots = @($Path) + @(
    [Environment]::GetFolderPath('StartMenu'),
    [Environment]::GetFolderPath('CommonStartMenu'),
    (Join-Path $up 'Desktop')
) | Where-Object { $_ } | Sort-Object -Unique

# Path fragments we never descend into or remove — things apps rely on.
$ExcludeFragments = @('\AppData\', '\Application Data\', '\Windows\', '\$Recycle.Bin\',
                      '\node_modules\', '\.git\', '\OneDrive', '\Microsoft\')

# Junk files that don't count as "real" content when -IgnoreJunk is set.
$JunkFiles = @('desktop.ini', 'thumbs.db', '.ds_store')

# --- Helpers -----------------------------------------------------------------

function Move-ToRecycleBin {
    param([string] $ItemPath, [switch] $Directory)
    Add-Type -AssemblyName Microsoft.VisualBasic
    if ($Directory) {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory(
            $ItemPath,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
    } else {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
            $ItemPath,
            [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
            [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
    }
}

function Test-Excluded {
    param([string] $FullPath)
    foreach ($frag in $ExcludeFragments) {
        if ($FullPath -like "*$frag*") { return $true }
    }
    return $false
}

function Test-HiddenOrSystem {
    param([System.IO.FileSystemInfo] $Item)
    $a = $Item.Attributes
    return (($a -band [IO.FileAttributes]::Hidden) -or ($a -band [IO.FileAttributes]::System))
}

function Test-ReparsePoint {
    param([System.IO.FileSystemInfo] $Item)
    return (($Item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}

# Count "real" files under a folder (recursively). Junk ignored only with -IgnoreJunk.
function Get-RealFileCount {
    param([string] $Dir)
    $files = Get-ChildItem -LiteralPath $Dir -File -Recurse -Force -ErrorAction SilentlyContinue
    if ($IgnoreJunk) {
        $files = $files | Where-Object { $JunkFiles -notcontains $_.Name.ToLowerInvariant() }
    }
    return @($files).Count
}

# --- Sweep 1: broken shortcuts -----------------------------------------------

function Find-BrokenShortcuts {
    $broken = @()
    $shell  = New-Object -ComObject WScript.Shell
    foreach ($root in $shortcutRoots) {
        if (-not (Test-Path $root)) { continue }
        $lnks = Get-ChildItem -LiteralPath $root -Filter *.lnk -File -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($lnk in $lnks) {
            if (Test-Excluded $lnk.FullName) { continue }
            if (-not $IncludeHidden -and (Test-HiddenOrSystem $lnk)) { continue }
            $target = $null
            try { $target = $shell.CreateShortcut($lnk.FullName).TargetPath } catch { continue }
            if ([string]::IsNullOrWhiteSpace($target)) { continue }   # Store/MSI shortcut — leave it
            if ($target -like '\\*') { continue }                     # network path — can't verify, skip
            if ($target -notmatch '^[A-Za-z]:\\') { continue }        # not a plain local path — skip
            if (-not (Test-Path -LiteralPath $target)) {
                $broken += [pscustomobject]@{ Shortcut = $lnk.FullName; Target = $target }
            }
        }
    }
    return $broken
}

# --- Sweep 2: empty folders --------------------------------------------------

function Find-EmptyFolders {
    $rootsNorm = @($Path | Where-Object { Test-Path $_ } | ForEach-Object { (Resolve-Path -LiteralPath $_).Path })
    $empty = @()
    foreach ($root in $rootsNorm) {
        $dirs = Get-ChildItem -LiteralPath $root -Directory -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($d in $dirs) {
            if (Test-ReparsePoint $d) { continue }                       # don't follow/flag junctions
            if (Test-Excluded $d.FullName) { continue }
            if (-not $IncludeHidden -and (Test-HiddenOrSystem $d)) { continue }
            if ((Get-RealFileCount $d.FullName) -eq 0) { $empty += $d }
        }
    }
    if ($empty.Count -eq 0) { return @() }

    # Keep only the TOP of each empty tree (parent not itself empty) so we report once per branch.
    $emptySet = @{}
    foreach ($d in $empty) { $emptySet[$d.FullName] = $true }
    $tops = $empty | Where-Object {
        $parent = $_.Parent
        -not ($parent -and $emptySet.ContainsKey($parent.FullName))
    }
    return @($tops | Sort-Object FullName)
}

# --- Run ---------------------------------------------------------------------

$mode = if ($Apply) { 'APPLY' } else { 'DRY RUN (nothing removed — add -Apply to commit)' }
Write-Host ""
Write-Host "Empty-Folder & Broken-Shortcut Sweeper" -ForegroundColor Cyan
Write-Host "Scope: $($Path -join '; ')" -ForegroundColor DarkGray
Write-Host "Mode: $mode" -ForegroundColor Yellow
Write-Host ("-" * 72)

$binned = 0

if (-not $NoShortcuts) {
    $broken = Find-BrokenShortcuts
    Write-Host ""
    Write-Host ("Broken shortcuts: {0}" -f @($broken).Count) -ForegroundColor Cyan
    foreach ($b in $broken) {
        Write-Host ("  DEAD  {0}" -f $b.Shortcut) -ForegroundColor Red
        Write-Host ("        -> missing target: {0}" -f $b.Target) -ForegroundColor DarkGray
        if ($Apply) {
            try { Move-ToRecycleBin $b.Shortcut; $binned++ }
            catch { Write-Host ("        (couldn't remove: {0})" -f $_.Exception.Message) -ForegroundColor Yellow }
        }
    }
}

if (-not $NoEmptyFolders) {
    $empties = Find-EmptyFolders
    Write-Host ""
    Write-Host ("Empty folders (top of each empty branch): {0}" -f @($empties).Count) -ForegroundColor Cyan
    foreach ($e in $empties) {
        Write-Host ("  EMPTY  {0}" -f $e.FullName) -ForegroundColor Red
        if ($Apply) {
            try { Move-ToRecycleBin $e.FullName -Directory; $binned++ }
            catch { Write-Host ("        (couldn't remove: {0})" -f $_.Exception.Message) -ForegroundColor Yellow }
        }
    }
}

Write-Host ""
Write-Host ("-" * 72)
if ($Apply) {
    Write-Host ("Sent to Recycle Bin: {0} item(s). Recover any from the bin if needed." -f $binned) -ForegroundColor Cyan
} else {
    Write-Host "This was a dry run. Re-run with -Apply to send these to the Recycle Bin." -ForegroundColor Yellow
}
Write-Host ""
