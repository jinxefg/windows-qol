<#
.SYNOPSIS
    Big File Finder — surfaces the biggest space hogs on your drive, with size, age,
    and when each was last opened, so you can see what's actually safe to clear.
    Safe by default: it only REPORTS. Removing anything is deliberately gated.

.DESCRIPTION
    Walks one or more folders, finds the largest files, and shows for each:
      SIZE        — how much space it's eating.
      AGE         — days since it was last modified (how old the content is).
      LAST OPENED — days since it was last read (how long since you touched it).

    The combination is the point: a 4 GB file you opened yesterday is probably a
    game or a project you want; a 4 GB file you haven't touched in two years is a
    far safer thing to clear. Big does NOT mean junk, so the finder won't delete on
    size alone (see -Apply).

    Default run is a REPORT — it lists the top files and the total they occupy, and
    touches nothing. -Apply can send files to the Recycle Bin (recoverable, never a
    permanent delete), but ONLY ones you've narrowed with a staleness filter
    (-OlderThanDays / -NotOpenedDays) or explicitly waved through with -Force. This
    makes "recycle my biggest files" impossible to do by accident.

.PARAMETER Path
    One or more folders to scan. Defaults to your whole user profile
    (Documents, Downloads, Desktop, Pictures, Videos, Music, etc.).
    Sub-folders are included unless you pass -NoRecurse.

.PARAMETER Top
    How many of the biggest files to list. Default 30. Set to 0 for "no limit"
    (every file that passes the filters), handy with -CsvPath.

.PARAMETER MinSizeMB
    Ignore files smaller than this (MB). Default 100 — we're hunting hogs, not
    trimming kilobytes. Lower it to cast a wider net.

.PARAMETER OlderThanDays
    Only consider files last MODIFIED more than this many days ago.

.PARAMETER NotOpenedDays
    Only consider files last ACCESSED more than this many days ago. See the note on
    last-access reliability below.

.PARAMETER Extension
    Only consider these extensions (e.g. -Extension .mp4,.iso,.zip). Omit for all.

.PARAMETER Apply
    Send the listed files to the Recycle Bin. Guarded: requires -OlderThanDays or
    -NotOpenedDays (so you're only ever clearing STALE big files), unless you pass
    -Force to override. Without -Apply the script only reports.

.PARAMETER Force
    Allow -Apply with no staleness filter — i.e. recycle the top files purely by
    size. Off by default on purpose; use only when you truly mean it.

.PARAMETER NoRecurse
    Scan only the top level of each -Path; don't descend into sub-folders.

.PARAMETER CsvPath
    Also write the full report (rank, size, age, last-opened, path) to this CSV.

.EXAMPLE
    .\big-file-finder.ps1
    Report the 30 biggest files (>=100 MB) across your user profile. Changes nothing.

.EXAMPLE
    .\big-file-finder.ps1 -Path "D:\" -Top 50 -MinSizeMB 500
    The 50 biggest files over 500 MB on the D: drive. Report only.

.EXAMPLE
    .\big-file-finder.ps1 -Extension .mp4,.mkv,.iso -OlderThanDays 180
    Big videos and disk images not modified in the last 6 months. Report only.

.EXAMPLE
    .\big-file-finder.ps1 -OlderThanDays 365 -NotOpenedDays 365 -Apply
    Send big files you haven't modified OR opened in a year to the Recycle Bin.

.NOTES
    Author: Astraea  |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+

    LAST-OPENED CAVEAT: Windows often has NTFS last-access-time updates DISABLED by
    default (for performance), so "last opened" can read the same as the created or
    modified date and may NOT reflect real usage. The script flags this when it looks
    suspicious. Treat -NotOpenedDays as a hint, not gospel; -OlderThanDays (modified
    time) is always reliable. Enable access-time tracking with:
        fsutil behavior set DisableLastAccess 0   (admin; takes effect going forward)
#>

[CmdletBinding()]
param(
    [string[]] $Path,
    [int]      $Top           = 30,
    [int]      $MinSizeMB     = 100,
    [int]      $OlderThanDays = 0,
    [int]      $NotOpenedDays = 0,
    [string[]] $Extension,
    [switch]   $Apply,
    [switch]   $Force,
    [switch]   $NoRecurse,
    [string]   $CsvPath
)

# --- Helpers -----------------------------------------------------------------

# Move to Recycle Bin (recoverable) rather than Remove-Item (gone forever).
function Move-ToRecycleBin {
    param([string] $FilePath)
    Add-Type -AssemblyName Microsoft.VisualBasic
    [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
        $FilePath,
        [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
        [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
    )
}

function Format-Size {
    param([long] $Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

# Days since a timestamp, as a whole number (never negative).
function Get-DaysSince {
    param([datetime] $When)
    $d = [int]((Get-Date) - $When).TotalDays
    if ($d -lt 0) { 0 } else { $d }
}

# --- Default paths: the usual user-profile folders ---------------------------

if (-not $Path -or $Path.Count -eq 0) {
    $Path = @(
        [Environment]::GetFolderPath('UserProfile')
    ) | Where-Object { $_ -and (Test-Path $_) }
}

# Normalize extensions to lowercase ".ext".
$extSet = $null
if ($Extension -and $Extension.Count -gt 0) {
    $extSet = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    foreach ($e in $Extension) {
        $x = $e.Trim()
        if ($x -and $x[0] -ne '.') { $x = '.' + $x }
        if ($x) { [void] $extSet.Add($x) }
    }
}

# --- Preflight ---------------------------------------------------------------

$Path = @($Path | Where-Object { $_ } | ForEach-Object {
    if (Test-Path -LiteralPath $_) { (Resolve-Path -LiteralPath $_).Path }
    else { Write-Warning "Folder not found, skipping: $_" }
})
if ($Path.Count -eq 0) { Write-Error "No valid folders to scan."; exit 1 }

$hasStaleFilter = ($OlderThanDays -gt 0) -or ($NotOpenedDays -gt 0)

# Guard: -Apply on size alone is reckless (big != junk). Require a staleness filter,
# or an explicit -Force. Refuse loudly rather than quietly recycle something wanted.
if ($Apply -and -not $hasStaleFilter -and -not $Force) {
    Write-Host ""
    Write-Error ("Refusing -Apply with no staleness filter: the biggest files are often things " +
                 "you WANT (games, videos, projects). Add -OlderThanDays and/or -NotOpenedDays to " +
                 "clear only stale files, or pass -Force if you really mean 'recycle by size alone'.")
    exit 1
}

$mode = if ($Apply) { 'APPLY (listed files -> Recycle Bin)' } else { 'REPORT ONLY (add -Apply to clear files)' }

Write-Host ""
Write-Host "Big File Finder" -ForegroundColor Cyan
Write-Host ("Scanning: {0}" -f ($Path -join '; ')) -ForegroundColor Cyan
$filterBits = @("min $MinSizeMB MB")
if ($OlderThanDays -gt 0) { $filterBits += "modified > $OlderThanDays d ago" }
if ($NotOpenedDays -gt 0) { $filterBits += "not opened in > $NotOpenedDays d" }
if ($extSet)             { $filterBits += ("ext: " + (($extSet) -join ',')) }
Write-Host ("Filters: {0}   |   Showing top {1}" -f ($filterBits -join '   |   '), $(if ($Top -gt 0) { $Top } else { 'ALL' })) -ForegroundColor DarkGray
Write-Host "Mode: $mode" -ForegroundColor Yellow
Write-Host ("-" * 72)

# --- Enumerate + filter ------------------------------------------------------

$minBytes   = [long]$MinSizeMB * 1MB
$now        = Get-Date
$oldCutoff  = if ($OlderThanDays -gt 0) { $now.AddDays(-$OlderThanDays) } else { $null }
$openCutoff = if ($NotOpenedDays -gt 0) { $now.AddDays(-$NotOpenedDays) } else { $null }

$matches = New-Object System.Collections.Generic.List[System.IO.FileInfo]
$scanned = 0

foreach ($root in $Path) {
    $items = Get-ChildItem -LiteralPath $root -File -Recurse:(-not $NoRecurse) -Force -ErrorAction SilentlyContinue
    foreach ($f in $items) {
        $scanned++
        if ($f.Length -lt $minBytes) { continue }
        if ($extSet -and -not $extSet.Contains($f.Extension)) { continue }
        if ($oldCutoff  -and $f.LastWriteTime  -ge $oldCutoff)  { continue }
        if ($openCutoff -and $f.LastAccessTime -ge $openCutoff) { continue }
        $matches.Add($f)
    }
}

Write-Host ("Scanned {0} files; {1} match the filters." -f $scanned, $matches.Count) -ForegroundColor DarkGray

if ($matches.Count -eq 0) {
    Write-Host "No files matched. (Lower -MinSizeMB, widen -Path, or relax the age filters.)" -ForegroundColor Yellow
    Write-Host ""; exit 0
}

# Biggest first; take the top N (0 = all).
$ordered = $matches | Sort-Object Length -Descending
if ($Top -gt 0) { $ordered = @($ordered | Select-Object -First $Top) } else { $ordered = @($ordered) }

# Heuristic: if almost every file's last-access == last-write, access tracking is
# very likely off. Flag it so -NotOpenedDays isn't trusted blindly.
$accessLooksOff = $false
if ($matches.Count -ge 5) {
    $sameCount = (@($matches | Where-Object {
        [math]::Abs(($_.LastAccessTime - $_.LastWriteTime).TotalMinutes) -lt 1
    })).Count
    if ($sameCount / $matches.Count -ge 0.95) { $accessLooksOff = $true }
}

# --- Report ------------------------------------------------------------------

Write-Host ("-" * 72)
Write-Host ("{0,4}  {1,10}  {2,8}  {3,10}  {4}" -f '#', 'SIZE', 'AGE', 'OPENED', 'PATH') -ForegroundColor DarkGray

$csvRows   = New-Object System.Collections.Generic.List[object]
$rank      = 0
$listedSum = [long]0

foreach ($f in $ordered) {
    $rank++
    $ageDays  = Get-DaysSince $f.LastWriteTime
    $openDays = Get-DaysSince $f.LastAccessTime
    $listedSum += $f.Length

    Write-Host ("{0,4}  {1,10}  {2,6}d  {3,8}d  {4}" -f `
        $rank, (Format-Size $f.Length), $ageDays, $openDays, $f.FullName)

    $csvRows.Add([pscustomobject]@{
        Rank           = $rank
        SizeBytes      = $f.Length
        Size           = (Format-Size $f.Length)
        AgeDays        = $ageDays
        LastOpenedDays = $openDays
        Modified       = $f.LastWriteTime.ToString('yyyy-MM-dd')
        LastOpened     = $f.LastAccessTime.ToString('yyyy-MM-dd')
        Path           = $f.FullName
    })
}

Write-Host ("-" * 72)
Write-Host ("Listed {0} files totalling {1}." -f $ordered.Count, (Format-Size $listedSum)) -ForegroundColor Cyan

if ($accessLooksOff) {
    Write-Host ("Heads up: 'OPENED' looks unreliable on this machine (last-access tracking is " +
                "probably off), so those numbers may just mirror the modified date. " +
                "-OlderThanDays is the dependable filter.") -ForegroundColor Yellow
}

# --- Optionally remove -------------------------------------------------------

if ($Apply) {
    if (-not $hasStaleFilter -and $Force) {
        Write-Host "-Force set: clearing by size alone (no staleness filter)." -ForegroundColor Yellow
    }
    $removed = 0; $removeErrors = 0; $freed = [long]0
    foreach ($f in $ordered) {
        try {
            Move-ToRecycleBin $f.FullName
            $removed++; $freed += $f.Length
            Write-Host ("  removed -> Recycle Bin: {0}" -f $f.FullName) -ForegroundColor Red
        } catch {
            $removeErrors++
            Write-Warning "Could not remove: $($f.FullName) -- $($_.Exception.Message)"
        }
    }
    Write-Host ("Removed to Recycle Bin: {0} files, {1} freed{2}" -f `
        $removed, (Format-Size $freed), $(if ($removeErrors) { "   (errors: $removeErrors)" } else { '' })) `
        -ForegroundColor $(if ($removeErrors) { 'Yellow' } else { 'Green' })
} else {
    Write-Host "This was a report. Re-run with -Apply (plus a staleness filter) to clear files." -ForegroundColor Yellow
}

if ($CsvPath) {
    try {
        $csvRows | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
        Write-Host ("Report written: {0}" -f (Resolve-Path -LiteralPath $CsvPath).Path) -ForegroundColor DarkGray
    } catch { Write-Warning "Could not write CSV: $($_.Exception.Message)" }
}
Write-Host ""
