<#
.SYNOPSIS
    Photo Organizer — sorts your photos (and videos) into dated Year\Month folders
    using the date the shot was actually TAKEN (EXIF), not when the file was copied.
    Safe by default: it only REPORTS, and it never deletes — it only moves or copies.

.DESCRIPTION
    For each image it reads the EXIF "DateTimeOriginal" tag — the moment the camera
    captured it — and files it into a folder like 2023\07 (July 2023). When a file has
    no readable EXIF date (screenshots, PNGs, most videos, some HEIC/RAW), it falls
    back to the earliest of the file's created / modified timestamps, which is the best
    available guess. Every row shows which date source was used, so you can trust it.

    Default run is a DRY RUN — it prints exactly where each file WOULD go and the full
    folder plan, and changes nothing. Add -Apply to actually move the files (or -Copy
    to copy them, leaving the originals in place). Nothing is ever deleted: the worst
    case is a file sitting in a different folder, one move away from undone.

    It's idempotent: a photo already sitting in its correct Year\Month folder is left
    alone, so you can run it again after adding new photos without reshuffling.

.PARAMETER Source
    Folder holding the photos to organize. Defaults to your Pictures folder.
    Sub-folders are scanned too (turn that off with -NoRecurse).

.PARAMETER Dest
    Where the dated folders are created. Defaults to -Source, i.e. it organizes your
    library in place. Point it elsewhere (e.g. an external drive) to gather photos
    into a fresh dated tree, especially with -Copy.

.PARAMETER Scheme
    Folder layout for the date:
      'Year\Month'      (default) -> 2023\07
      'Year\MonthName'            -> 2023\07-July
      'Year'                      -> 2023
      'Year-Month'                -> 2023-07   (single flat folder per month)

.PARAMETER Copy
    Copy files into the dated folders instead of moving them (originals stay put).
    Safer when -Dest is a different drive and you want to verify before clearing.

.PARAMETER Apply
    Actually move (or copy) the files. Without this, the script only reports.

.PARAMETER Include
    Which file kinds to organize: Images, Video, or Both. Default 'Images'.

.PARAMETER NoRecurse
    Scan only the top level of -Source; don't descend into sub-folders.

.PARAMETER CsvPath
    Also write the full plan (date, date source, from, to) to this CSV file.

.EXAMPLE
    .\photo-organizer.ps1
    Dry run over your Pictures folder — shows the Year\Month plan, changes nothing.

.EXAMPLE
    .\photo-organizer.ps1 -Apply
    Organize your Pictures library in place into Year\Month folders by capture date.

.EXAMPLE
    .\photo-organizer.ps1 -Source "D:\Camera Dump" -Dest "E:\Photos" -Copy -Apply
    Copy everything from the camera dump into a tidy dated tree on E:, keeping originals.

.EXAMPLE
    .\photo-organizer.ps1 -Include Both -Scheme 'Year\MonthName' -Apply
    Organize photos AND videos into e.g. 2023\07-July.

.NOTES
    Author: Astraea  |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+

    EXIF is read without decoding the full image (fast, low memory). Formats with no
    EXIF date, or unreadable EXIF, fall back to the earliest file timestamp — the row
    is marked 'file-date' so you know. Nothing is ever deleted; -Apply only moves, and
    -Copy only copies. Name collisions are auto-resolved (file (1).jpg, (2)...).
#>

[CmdletBinding()]
param(
    [string] $Source,
    [string] $Dest,
    [ValidateSet('Year\Month', 'Year\MonthName', 'Year', 'Year-Month')]
    [string] $Scheme = 'Year\Month',
    [switch] $Copy,
    [switch] $Apply,
    [ValidateSet('Images', 'Video', 'Both')]
    [string] $Include = 'Images',
    [switch] $NoRecurse,
    [string] $CsvPath
)

# --- Extension sets ----------------------------------------------------------
$ImageExt = @('.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp', '.heic', '.heif',
              '.tiff', '.tif', '.raw', '.cr2', '.nef', '.arw', '.dng')
$VideoExt = @('.mp4', '.mkv', '.mov', '.avi', '.wmv', '.flv', '.webm', '.m4v',
              '.mpg', '.mpeg', '.3gp', '.ts', '.m2ts')
# System.Drawing can only read EXIF from these; others always use the file date.
$ExifCapable = @('.jpg', '.jpeg', '.tiff', '.tif')

$wantExts = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
if ($Include -ne 'Video') { foreach ($e in $ImageExt) { [void] $wantExts.Add($e) } }
if ($Include -ne 'Images') { foreach ($e in $VideoExt) { [void] $wantExts.Add($e) } }

$exifSet = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
foreach ($e in $ExifCapable) { [void] $exifSet.Add($e) }

# --- EXIF reader -------------------------------------------------------------
# Try to load System.Drawing; if it isn't available (e.g. non-Windows PowerShell),
# we degrade gracefully to file dates for everything.
$drawingOk = $false
try { Add-Type -AssemblyName System.Drawing -ErrorAction Stop; $drawingOk = $true }
catch { Write-Warning "System.Drawing unavailable; falling back to file dates for all files." }

# EXIF DateTimeOriginal = property id 36867, ASCII "yyyy:MM:dd HH:mm:ss".
function Get-ExifDate {
    param([string] $FilePath)
    if (-not $drawingOk) { return $null }
    $stream = $null; $img = $null
    try {
        $stream = [System.IO.File]::Open($FilePath, 'Open', 'Read', 'ReadWrite')
        # validateImageData=$false -> read metadata without decoding pixels (fast).
        $img = [System.Drawing.Image]::FromStream($stream, $false, $false)
        $ids = $img.PropertyIdList
        if ($ids -notcontains 36867) { return $null }
        $prop  = $img.GetPropertyItem(36867)
        $raw   = [System.Text.Encoding]::ASCII.GetString($prop.Value)
        $clean = $raw.Trim([char]0).Trim()
        if (-not $clean) { return $null }
        $dt = [datetime]::MinValue
        if ([datetime]::TryParseExact($clean, 'yyyy:MM:dd HH:mm:ss',
                [System.Globalization.CultureInfo]::InvariantCulture,
                [System.Globalization.DateTimeStyles]::None, [ref]$dt)) {
            return $dt
        }
        return $null
    } catch {
        return $null
    } finally {
        if ($img)    { $img.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

# Best date for a file: EXIF capture date if we can get it, else earliest file stamp.
function Get-PhotoDate {
    param([System.IO.FileInfo] $File)
    if ($exifSet.Contains($File.Extension)) {
        $exif = Get-ExifDate $File.FullName
        if ($exif) { return [pscustomobject]@{ Date = $exif; Source = 'exif' } }
    }
    $earliest = $File.LastWriteTime
    if ($File.CreationTime -lt $earliest) { $earliest = $File.CreationTime }
    return [pscustomobject]@{ Date = $earliest; Source = 'file-date' }
}

# Sub-path for a date under the chosen scheme.
function Get-DateFolder {
    param([datetime] $Date)
    switch ($Scheme) {
        'Year\Month'     { return (Join-Path ('{0:yyyy}' -f $Date) ('{0:MM}' -f $Date)) }
        'Year\MonthName' { return (Join-Path ('{0:yyyy}' -f $Date) ('{0:MM}-MMMM' -f $Date)) }
        'Year'           { return ('{0:yyyy}' -f $Date) }
        'Year-Month'     { return ('{0:yyyy}-{0:MM}' -f $Date) }
    }
}

# Move/copy into a folder, auto-renaming on collision (file (1).ext, (2)...).
function Move-Unique {
    param([string] $Source, [string] $DestDir, [bool] $DoCopy)
    if (-not (Test-Path -LiteralPath $DestDir)) {
        New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
    }
    $name   = [System.IO.Path]::GetFileNameWithoutExtension($Source)
    $ext    = [System.IO.Path]::GetExtension($Source)
    $target = Join-Path $DestDir ([System.IO.Path]::GetFileName($Source))
    $i = 1
    while (Test-Path -LiteralPath $target) {
        $target = Join-Path $DestDir ("{0} ({1}){2}" -f $name, $i, $ext)
        $i++
    }
    if ($DoCopy) { Copy-Item -LiteralPath $Source -Destination $target }
    else         { Move-Item -LiteralPath $Source -Destination $target }
    return $target
}

# --- Preflight ---------------------------------------------------------------

if (-not $Source) { $Source = [Environment]::GetFolderPath('MyPictures') }
if (-not (Test-Path -LiteralPath $Source)) { Write-Error "Source folder not found: $Source"; exit 1 }
$Source = (Resolve-Path -LiteralPath $Source).Path
if (-not $Dest) { $Dest = $Source }
if (-not (Test-Path -LiteralPath $Dest)) {
    if ($Apply) { New-Item -ItemType Directory -Path $Dest -Force | Out-Null }
}
# Resolve dest if it now exists; otherwise keep the literal (dry run may not create it).
if (Test-Path -LiteralPath $Dest) { $Dest = (Resolve-Path -LiteralPath $Dest).Path }

$verb = if ($Copy) { 'COPY' } else { 'MOVE' }
$mode = if ($Apply) { "APPLY ($verb into dated folders)" } else { "DRY RUN (report only — add -Apply to $($verb.ToLower()))" }

Write-Host ""
Write-Host "Photo Organizer" -ForegroundColor Cyan
Write-Host ("Source: {0}" -f $Source) -ForegroundColor Cyan
Write-Host ("Dest:   {0}" -f $Dest) -ForegroundColor Cyan
Write-Host ("Scheme: {0}   |   Include: {1}   |   Action: {2}" -f $Scheme, $Include, $verb) -ForegroundColor DarkGray
Write-Host "Mode: $mode" -ForegroundColor Yellow
Write-Host ("-" * 72)

# --- Enumerate ---------------------------------------------------------------

$files = @(Get-ChildItem -LiteralPath $Source -File -Recurse:(-not $NoRecurse) -Force -ErrorAction SilentlyContinue |
           Where-Object { $wantExts.Contains($_.Extension) })

Write-Host ("Candidates: {0} file(s)" -f $files.Count) -ForegroundColor DarkGray
if ($files.Count -eq 0) {
    Write-Host "Nothing to organize. (Check -Source, -Include, or -NoRecurse.)" -ForegroundColor Yellow
    Write-Host ""; exit 0
}

# --- Plan + (optionally) act -------------------------------------------------

$csvRows    = New-Object System.Collections.Generic.List[object]
$folderTally = @{}      # dated folder -> count
$planned    = 0
$skipped    = 0         # already in the right place
$exifHits   = 0
$fileDates  = 0
$acted      = 0
$errors     = 0

foreach ($f in $files) {
    $info   = Get-PhotoDate $f
    $sub    = Get-DateFolder $info.Date
    $destDir = Join-Path $Dest $sub
    if ($info.Source -eq 'exif') { $exifHits++ } else { $fileDates++ }

    # Idempotent: already sitting directly in its correct dated folder? Leave it.
    $parent = Split-Path -Parent $f.FullName
    if ($parent -eq (Join-Path $Dest $sub)) {
        $skipped++
        continue
    }

    $planned++
    if (-not $folderTally.ContainsKey($sub)) { $folderTally[$sub] = 0 }
    $folderTally[$sub]++

    $srcTag = if ($info.Source -eq 'exif') { 'exif' } else { 'file' }
    Write-Host ("  {0:yyyy-MM-dd} [{1}]  {2}  ->  {3}\" -f $info.Date, $srcTag, $f.Name, $sub)

    $finalTo = Join-Path $destDir $f.Name
    if ($Apply) {
        try {
            $finalTo = Move-Unique $f.FullName $destDir $Copy.IsPresent
            $acted++
        } catch {
            $errors++
            Write-Warning "Could not $($verb.ToLower()): $($f.FullName) -- $($_.Exception.Message)"
        }
    }

    $csvRows.Add([pscustomobject]@{
        Date       = $info.Date.ToString('yyyy-MM-dd')
        DateSource = $info.Source
        Folder     = $sub
        From       = $f.FullName
        To         = $finalTo
    })
}

Write-Host ("-" * 72)
if ($folderTally.Count -gt 0) {
    Write-Host "Folder plan:" -ForegroundColor Cyan
    foreach ($k in ($folderTally.Keys | Sort-Object)) {
        Write-Host ("  {0,-18} {1,5} file(s)" -f $k, $folderTally[$k]) -ForegroundColor DarkGray
    }
    Write-Host ("-" * 72)
}

Write-Host ("To {0}: {1}   Already filed: {2}   (EXIF dates: {3}, file dates: {4})" -f `
    $verb.ToLower(), $planned, $skipped, $exifHits, $fileDates) -ForegroundColor Cyan

if ($Apply) {
    Write-Host ("{0}d: {1}{2}" -f $verb, $acted, $(if ($errors) { "   (errors: $errors)" } else { '' })) `
        -ForegroundColor $(if ($errors) { 'Yellow' } else { 'Green' })
} elseif ($planned -gt 0) {
    Write-Host ("This was a dry run. Re-run with -Apply to {0} the files." -f $verb.ToLower()) -ForegroundColor Yellow
}

if ($CsvPath) {
    try {
        $csvRows | Export-Csv -LiteralPath $CsvPath -NoTypeInformation -Encoding UTF8
        Write-Host ("Plan written: {0}" -f (Resolve-Path -LiteralPath $CsvPath).Path) -ForegroundColor DarkGray
    } catch { Write-Warning "Could not write CSV: $($_.Exception.Message)" }
}
Write-Host ""
