<#
.SYNOPSIS
    Duplicate Finder — finds byte-for-byte identical media files (photos, video,
    music, and friends) so you can reclaim the space. Safe by default: it only
    REPORTS until you say otherwise, and it never deletes to oblivion.

.DESCRIPTION
    Finds true duplicates by CONTENT, not by name — two files are duplicates only if
    their bytes are identical, so "IMG_4471.jpg" and "beach copy.jpg" are caught, and
    two different photos that happen to share a name are NOT.

    It's fast on big libraries because it never hashes more than it must:
      1) SIZE      — group files by exact byte length. Anything with a unique size
                     can't have a twin, so it's dropped without ever being read.
      2) QUICKHASH — for same-size files, hash just the first & last 64 KB. Cheap,
                     and it splits apart most near-misses (common on video).
      3) FULLHASH  — only files that survive both passes get a full SHA-256. That
                     hash is the final word: same hash = identical bytes.

    Default run is a DRY RUN — it prints the duplicate groups and how much space you
    could reclaim, and touches nothing. Add -Apply to actually remove the extra
    copies. Even then it keeps ONE copy of every file and sends the rest to the
    Recycle Bin (recoverable), never a permanent delete.

.PARAMETER Path
    One or more folders to scan. Defaults to your Pictures, Videos, and Music folders.
    Sub-folders are included (turn that off with -NoRecurse).

.PARAMETER Category
    Which media to consider: Images, Video, Audio, or All. Default 'Media' = images +
    video + audio together. 'All' hashes every file type (documents, archives, etc.).
    Accepts a comma-separated list, e.g. -Category Images,Video.

.PARAMETER Apply
    Actually remove the redundant copies (to the Recycle Bin). Without this, the
    script only reports — so a first run can never cost you anything.

.PARAMETER Keep
    Which copy in each duplicate group to KEEP. The rest are the ones removed.
      Oldest       (default) — the earliest file; usually the real original.
      Newest       — the most recently modified copy.
      ShortestPath — the copy with the shortest full path (often the "main" one,
                     not the one buried in a Copy of Copy of... folder).
    A -PreferKeep match (below) always wins over this.

.PARAMETER PreferKeep
    A text fragment. In any group, a copy whose full path contains this fragment is
    always the one kept (e.g. -PreferKeep '\Pictures\' to always keep the copy that
    already lives in your Pictures library over the one in Downloads).

.PARAMETER MinSizeKB
    Ignore files smaller than this (KB). Default 10 — skips thumbnails, tiny icons,
    and empty files, which are duplicated everywhere and rarely worth deleting.

.PARAMETER NoRecurse
    Scan only the top level of each -Path; don't descend into sub-folders.

.PARAMETER CsvPath
    Also write the full duplicate report to this CSV file (group, action, size, path).

.EXAMPLE
    .\duplicate-finder.ps1
    Dry run over Pictures, Videos, and Music — shows every duplicate group and the
    space you'd reclaim. Changes nothing.

.EXAMPLE
    .\duplicate-finder.ps1 -Path "D:\Photos" -Category Images
    Hunt duplicate images under D:\Photos (and its sub-folders). Report only.

.EXAMPLE
    .\duplicate-finder.ps1 -Apply -Keep ShortestPath -PreferKeep '\Pictures\'
    Remove extra copies for real: keep the copy in your Pictures library when there
    is one, otherwise the one with the shortest path; the rest go to the Recycle Bin.

.EXAMPLE
    .\duplicate-finder.ps1 -Path "$env:USERPROFILE\Downloads" -Category All -CsvPath dupes.csv
    Find duplicates of ANY file type in Downloads and save a CSV report.

.NOTES
    Author: Astraea |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+
    A duplicate group is only ever thinned, never emptied — one copy always survives,
    and removals go to the Recycle Bin, so a mistake is one restore away.
#>

[CmdletBinding()]
param(
    [string[]] $Path,
    [ValidateSet('Media', 'Images', 'Video', 'Audio', 'All')]
    [string[]] $Category   = @('Media'),
    [switch]   $Apply,
    [ValidateSet('Oldest', 'Newest', 'ShortestPath')]
    [string]   $Keep       = 'Oldest',
    [string]   $PreferKeep,
    [int]      $MinSizeKB  = 10,
    [switch]   $NoRecurse,
    [string]   $CsvPath
)

# --- Extension sets per category ---------------------------------------------
# Edit freely. 'All' ignores these and considers every file.
$Extensions = @{
    Images = @('.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp', '.svg', '.heic',
               '.heif', '.tiff', '.tif', '.ico', '.raw', '.cr2', '.nef', '.arw', '.dng')
    Video  = @('.mp4', '.mkv', '.mov', '.avi', '.wmv', '.flv', '.webm', '.m4v',
               '.mpg', '.mpeg', '.3gp', '.ts', '.m2ts')
    Audio  = @('.mp3', '.wav', '.flac', '.aac', '.ogg', '.oga', '.m4a', '.wma',
               '.opus', '.aiff', '.alac')
}

# --- Resolve which extensions we're actually scanning ------------------------
$wantAll  = $Category -contains 'All'
$wantExts = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
if (-not $wantAll) {
    $groups = @()
    if ($Category -contains 'Media') { $groups += 'Images', 'Video', 'Audio' }
    foreach ($c in 'Images', 'Video', 'Audio') { if ($Category -contains $c) { $groups += $c } }
    foreach ($g in ($groups | Select-Object -Unique)) {
        foreach ($e in $Extensions[$g]) { [void] $wantExts.Add($e) }
    }
}

# --- Default paths: Pictures, Videos, Music ----------------------------------
if (-not $Path -or $Path.Count -eq 0) {
    $Path = @(
        [Environment]::GetFolderPath('MyPictures'),
        [Environment]::GetFolderPath('MyVideos'),
        [Environment]::GetFolderPath('MyMusic')
    ) | Where-Object { $_ -and (Test-Path $_) }
}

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

# Read exactly $Count bytes from the current position (looping — a single Read can
# legally return fewer bytes than asked). Returns the buffer, trimmed if the file
# ended early. Reading fully matters: a short read could split two real duplicates.
function Read-Block {
    param([System.IO.Stream] $Stream, [int] $Count)
    $buf = New-Object byte[] $Count
    $off = 0
    while ($off -lt $Count) {
        $n = $Stream.Read($buf, $off, $Count - $off)
        if ($n -le 0) { break }
        $off += $n
    }
    if ($off -eq $Count) { return ,$buf }
    $trimmed = New-Object byte[] $off
    [System.Array]::Copy($buf, 0, $trimmed, 0, $off)
    return ,$trimmed
}

# Cheap fingerprint: first + last 64 KB (or the whole file if smaller). Enough to
# split most same-size files apart before we pay for a full hash. Not authoritative.
function Get-QuickHash {
    param([System.IO.FileInfo] $File)
    $chunk  = 65536
    $sha    = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::Open($File.FullName, 'Open', 'Read', 'ReadWrite')
    try {
        $len = $stream.Length
        if ($len -le ($chunk * 2)) {
            $buf  = Read-Block $stream ([int]$len)
            $hash = $sha.ComputeHash($buf)
        } else {
            $head = Read-Block $stream $chunk
            [void] $stream.Seek(-$chunk, 'End')
            $tail = Read-Block $stream $chunk
            $combined = New-Object byte[] ($head.Length + $tail.Length)
            [System.Array]::Copy($head, 0, $combined, 0, $head.Length)
            [System.Array]::Copy($tail, 0, $combined, $head.Length, $tail.Length)
            $hash = $sha.ComputeHash($combined)
        }
    } finally {
        $stream.Dispose(); $sha.Dispose()
    }
    return [System.BitConverter]::ToString($hash)
}

# Authoritative: full-file SHA-256. Same value = byte-for-byte identical.
function Get-FullHash {
    param([System.IO.FileInfo] $File)
    return (Get-FileHash -LiteralPath $File.FullName -Algorithm SHA256).Hash
}

# Pick the keeper index in a group of same-content files.
function Get-KeeperIndex {
    param([System.IO.FileInfo[]] $Group)

    # 1) -PreferKeep wins outright: first file whose path contains the fragment.
    if ($PreferKeep) {
        for ($i = 0; $i -lt $Group.Count; $i++) {
            if ($Group[$i].FullName -like "*$PreferKeep*") { return $i }
        }
    }

    # 2) Otherwise by the -Keep strategy.
    $best = 0
    for ($i = 1; $i -lt $Group.Count; $i++) {
        $cur = $Group[$i]; $bst = $Group[$best]
        switch ($Keep) {
            'Oldest'       { if ($cur.LastWriteTime -lt $bst.LastWriteTime) { $best = $i } }
            'Newest'       { if ($cur.LastWriteTime -gt $bst.LastWriteTime) { $best = $i } }
            'ShortestPath' { if ($cur.FullName.Length -lt $bst.FullName.Length) { $best = $i } }
        }
    }
    return $best
}

function Format-Size {
    param([long] $Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

# --- Preflight ---------------------------------------------------------------

$Path = @($Path | Where-Object { $_ } | ForEach-Object {
    if (Test-Path -LiteralPath $_) { (Resolve-Path -LiteralPath $_).Path }
    else { Write-Warning "Folder not found, skipping: $_" }
})
if ($Path.Count -eq 0) { Write-Error "No valid folders to scan."; exit 1 }

$mode = if ($Apply) { 'APPLY (extra copies -> Recycle Bin)' } else { 'DRY RUN (report only — add -Apply to remove copies)' }
$scope = if ($wantAll) { 'ALL file types' } else { "$($wantExts.Count) media extensions" }

Write-Host ""
Write-Host "Duplicate Finder" -ForegroundColor Cyan
Write-Host ("Scanning: {0}" -f ($Path -join '; ')) -ForegroundColor Cyan
Write-Host "Looking at: $scope   |   Keep: $Keep$(if($PreferKeep){" (prefer *$PreferKeep*)"})   |   Min size: $MinSizeKB KB" -ForegroundColor DarkGray
Write-Host "Mode: $mode" -ForegroundColor Yellow
Write-Host ("-" * 68)

# --- Stage 0: enumerate candidate files --------------------------------------

$minBytes = [long]$MinSizeKB * 1KB
$candidates = New-Object System.Collections.Generic.List[System.IO.FileInfo]

foreach ($root in $Path) {
    $items = Get-ChildItem -LiteralPath $root -File -Recurse:(-not $NoRecurse) -Force -ErrorAction SilentlyContinue
    foreach ($f in $items) {
        if ($f.Length -lt $minBytes) { continue }
        if (-not $wantAll -and -not $wantExts.Contains($f.Extension)) { continue }
        $candidates.Add($f)
    }
}

Write-Host ("Candidates: {0} files" -f $candidates.Count) -ForegroundColor DarkGray
if ($candidates.Count -eq 0) {
    Write-Host "Nothing to compare. (Widen -Path or -Category, or lower -MinSizeKB.)" -ForegroundColor Yellow
    Write-Host ""; exit 0
}

# --- Stage 1: group by exact size; keep only sizes shared by 2+ files ---------

$bySize = @{}
foreach ($f in $candidates) {
    if (-not $bySize.ContainsKey($f.Length)) { $bySize[$f.Length] = New-Object System.Collections.Generic.List[System.IO.FileInfo] }
    $bySize[$f.Length].Add($f)
}
$sizeContenders = @($bySize.Values | Where-Object { $_.Count -gt 1 })
$stage1Files = ($sizeContenders | ForEach-Object { $_.Count } | Measure-Object -Sum).Sum
if (-not $stage1Files) { $stage1Files = 0 }

# --- Stage 2: quick-hash within each size bucket; keep quick-hashes shared 2+ --

$quickContenders = New-Object System.Collections.Generic.List[System.Collections.Generic.List[System.IO.FileInfo]]
foreach ($bucket in $sizeContenders) {
    $byQuick = @{}
    foreach ($f in $bucket) {
        try { $q = Get-QuickHash $f } catch { Write-Warning "Unreadable, skipping: $($f.FullName)"; continue }
        $key = "$($f.Length):$q"
        if (-not $byQuick.ContainsKey($key)) { $byQuick[$key] = New-Object System.Collections.Generic.List[System.IO.FileInfo] }
        $byQuick[$key].Add($f)
    }
    foreach ($grp in $byQuick.Values) { if ($grp.Count -gt 1) { $quickContenders.Add($grp) } }
}

# --- Stage 3: full SHA-256 confirms real duplicates --------------------------

$dupeGroups = New-Object System.Collections.Generic.List[System.IO.FileInfo[]]
foreach ($bucket in $quickContenders) {
    $byFull = @{}
    foreach ($f in $bucket) {
        try { $h = Get-FullHash $f } catch { Write-Warning "Unreadable, skipping: $($f.FullName)"; continue }
        if (-not $byFull.ContainsKey($h)) { $byFull[$h] = New-Object System.Collections.Generic.List[System.IO.FileInfo] }
        $byFull[$h].Add($f)
    }
    foreach ($grp in $byFull.Values) { if ($grp.Count -gt 1) { $dupeGroups.Add($grp.ToArray()) } }
}

# --- Report + (optionally) remove --------------------------------------------

Write-Host ("Compared {0} same-size files -> {1} duplicate group(s) found." -f $stage1Files, $dupeGroups.Count) -ForegroundColor DarkGray
Write-Host ("-" * 68)

$csvRows      = New-Object System.Collections.Generic.List[object]
$groupNo      = 0
$redundant    = 0
$reclaimable  = [long]0
$removed      = 0
$removeErrors = 0

# Biggest space wins first — most reclaimable groups at the top. Wrap each group in
# an object before sorting so a lone group isn't unrolled into its files (PS gotcha).
$sortable = foreach ($g in $dupeGroups) {
    [pscustomobject]@{ Files = $g; Waste = ($g[0].Length * ($g.Count - 1)) }
}
$ordered = $sortable | Sort-Object Waste -Descending

foreach ($entry in $ordered) {
    $group = $entry.Files
    $groupNo++
    $keepIdx  = Get-KeeperIndex $group
    $eachSize = $group[0].Length
    $wasteHere = $eachSize * ($group.Count - 1)
    $redundant   += ($group.Count - 1)
    $reclaimable += $wasteHere

    Write-Host ("[{0}] {1} copies x {2}  ->  reclaim {3}" -f `
        $groupNo, $group.Count, (Format-Size $eachSize), (Format-Size $wasteHere)) -ForegroundColor Cyan

    for ($i = 0; $i -lt $group.Count; $i++) {
        $f = $group[$i]
        if ($i -eq $keepIdx) {
            Write-Host ("    KEEP  {0}" -f $f.FullName) -ForegroundColor Green
            $csvRows.Add([pscustomobject]@{ Group = $groupNo; Action = 'KEEP'; SizeBytes = $f.Length; Path = $f.FullName })
        } else {
            Write-Host ("    DUP   {0}   -> Recycle Bin" -f $f.FullName) -ForegroundColor Red
            $csvRows.Add([pscustomobject]@{ Group = $groupNo; Action = 'REMOVE'; SizeBytes = $f.Length; Path = $f.FullName })
            if ($Apply) {
                try { Move-ToRecycleBin $f.FullName; $removed++ }
                catch { Write-Warning "Could not remove: $($f.FullName) -- $($_.Exception.Message)"; $removeErrors++ }
            }
        }
    }
}

Write-Host ("-" * 68)
Write-Host ("Duplicate groups: {0}   Redundant copies: {1}   Reclaimable: {2}" -f `
    $dupeGroups.Count, $redundant, (Format-Size $reclaimable)) -ForegroundColor Cyan

if ($Apply) {
    Write-Host ("Removed to Recycle Bin: {0}{1}" -f $removed, $(if ($removeErrors) { "   (errors: $removeErrors)" } else { '' })) `
        -ForegroundColor $(if ($removeErrors) { 'Yellow' } else { 'Green' })
} elseif ($dupeGroups.Count -gt 0) {
    Write-Host "This was a dry run. Re-run with -Apply to send the extra copies to the Recycle Bin." -ForegroundColor Yellow
}

if ($CsvPath) {
    try {
        $csvRows | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
        Write-Host ("Report written: {0}" -f (Resolve-Path -LiteralPath $CsvPath).Path) -ForegroundColor DarkGray
    } catch { Write-Warning "Could not write CSV: $($_.Exception.Message)" }
}
Write-Host ""
