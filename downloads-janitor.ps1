<#
.SYNOPSIS
    Downloads Janitor — sorts your Downloads folder by file type and sweeps out
    stale files. Safe by default: nothing is permanently deleted, previews first.

.DESCRIPTION
    Two jobs in one pass:
      1) SORT   — moves loose files in Downloads into typed sub-folders
                  (Documents, Images, Video, Audio, Archives, Installers, Code, Other).
      2) SWEEP  — files older than -AgeDays are moved to the Recycle Bin (recoverable),
                  NOT nuked. Turn sweeping off with -NoSweep.

    Default run is a DRY RUN — it shows exactly what it *would* do and touches nothing.
    Add -Apply to actually move files. This makes it impossible to wreck your folder
    by accident on the first run.

.PARAMETER Path
    Folder to tidy. Defaults to your Downloads folder under your user profile.

.PARAMETER AgeDays
    Files last modified more than this many days ago get swept to the Recycle Bin.
    Default 30. Set to 0 to disable age-based sweeping (same as -NoSweep).

.PARAMETER Apply
    Actually perform the moves. Without this, the script only reports (dry run).

.PARAMETER NoSweep
    Only sort by type; never sweep old files.

.PARAMETER NoSort
    Only sweep old files; never sort by type.

.EXAMPLE
    .\downloads-janitor.ps1
    Dry run against your Downloads folder — shows the plan, changes nothing.

.EXAMPLE
    .\downloads-janitor.ps1 -Apply
    Sort + sweep for real.

.EXAMPLE
    .\downloads-janitor.ps1 -Apply -AgeDays 60 -NoSort
    Only sweep files older than 60 days to the Recycle Bin; don't reorganize.

.NOTES
    Author: Astraea ✨  |  For: Allysa  |  PowerShell 5.1+ / PowerShell 7+
#>

[CmdletBinding()]
param(
    [string] $Path    = (Join-Path $env:USERPROFILE 'Downloads'),
    [int]    $AgeDays  = 30,
    [switch] $Apply,
    [switch] $NoSweep,
    [switch] $NoSort
)

# --- Category map: extension -> destination sub-folder ------------------------
# Edit freely. Anything not listed lands in "Other".
$Categories = @{
    Documents  = @('.pdf', '.doc', '.docx', '.txt', '.rtf', '.odt', '.md',
                   '.xls', '.xlsx', '.csv', '.ppt', '.pptx', '.epub', '.mobi')
    Images     = @('.jpg', '.jpeg', '.png', '.gif', '.bmp', '.webp', '.svg',
                   '.heic', '.tiff', '.ico', '.raw')
    Video      = @('.mp4', '.mkv', '.mov', '.avi', '.wmv', '.flv', '.webm', '.m4v')
    Audio      = @('.mp3', '.wav', '.flac', '.aac', '.ogg', '.m4a', '.wma')
    Archives   = @('.zip', '.rar', '.7z', '.tar', '.gz', '.bz2', '.xz', '.iso')
    Installers = @('.exe', '.msi', '.msix', '.appx', '.bat', '.cmd', '.ps1')
    Code       = @('.py', '.js', '.ts', '.jsx', '.tsx', '.html', '.css', '.json',
                   '.xml', '.yml', '.yaml', '.sql', '.sh', '.dart', '.go', '.rs',
                   '.java', '.c', '.cpp', '.cs')
}

# Files still downloading — never touch these.
$SkipExtensions = @('.crdownload', '.part', '.tmp', '.partial', '.!ut', '.opdownload')

# --- Helpers -----------------------------------------------------------------

function Get-Category {
    param([string] $Extension)
    $ext = $Extension.ToLowerInvariant()
    foreach ($name in $Categories.Keys) {
        if ($Categories[$name] -contains $ext) { return $name }
    }
    return 'Other'
}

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

# Move a file into a folder, auto-renaming on collision (file (1).ext, (2)...).
function Move-Unique {
    param([string] $Source, [string] $DestDir)
    if (-not (Test-Path $DestDir)) { New-Item -ItemType Directory -Path $DestDir -Force | Out-Null }
    $name   = [System.IO.Path]::GetFileNameWithoutExtension($Source)
    $ext    = [System.IO.Path]::GetExtension($Source)
    $target = Join-Path $DestDir ([System.IO.Path]::GetFileName($Source))
    $i = 1
    while (Test-Path $target) {
        $target = Join-Path $DestDir ("{0} ({1}){2}" -f $name, $i, $ext)
        $i++
    }
    Move-Item -LiteralPath $Source -Destination $target
    return $target
}

# --- Preflight ---------------------------------------------------------------

if (-not (Test-Path $Path)) {
    Write-Error "Folder not found: $Path"
    exit 1
}
if ($NoSweep) { $AgeDays = 0 }

$mode = if ($Apply) { 'APPLY' } else { 'DRY RUN (nothing will move — add -Apply to commit)' }
Write-Host ""
Write-Host "Downloads Janitor  ->  $Path" -ForegroundColor Cyan
Write-Host "Mode: $mode" -ForegroundColor Yellow
if ($AgeDays -gt 0 -and -not $NoSweep) {
    Write-Host "Sweep: files older than $AgeDays days -> Recycle Bin" -ForegroundColor Yellow
}
Write-Host ("-" * 60)

$cutoff = (Get-Date).AddDays(-$AgeDays)

$sorted = 0; $swept = 0; $skipped = 0

# Only loose files at the top level — leave sub-folders alone.
$files = Get-ChildItem -LiteralPath $Path -File -ErrorAction SilentlyContinue

foreach ($f in $files) {
    $ext = $f.Extension.ToLowerInvariant()

    if ($SkipExtensions -contains $ext) {
        Write-Host "  skip (in progress): $($f.Name)" -ForegroundColor DarkGray
        $skipped++
        continue
    }

    # SWEEP first: old files go to the bin instead of being reshuffled.
    if (-not $NoSweep -and $AgeDays -gt 0 -and $f.LastWriteTime -lt $cutoff) {
        $age = [int]((Get-Date) - $f.LastWriteTime).TotalDays
        Write-Host "  SWEEP ($age d): $($f.Name)  -> Recycle Bin" -ForegroundColor Red
        if ($Apply) { Move-ToRecycleBin $f.FullName }
        $swept++
        continue
    }

    # SORT: into its typed folder.
    if (-not $NoSort) {
        $cat  = Get-Category $ext
        Write-Host "  sort: $($f.Name)  -> $cat\" -ForegroundColor Green
        if ($Apply) { Move-Unique $f.FullName (Join-Path $Path $cat) | Out-Null }
        $sorted++
    }
}

Write-Host ("-" * 60)
Write-Host ("Sorted: {0}   Swept: {1}   Skipped: {2}" -f $sorted, $swept, $skipped) -ForegroundColor Cyan
if (-not $Apply) {
    Write-Host "This was a dry run. Re-run with -Apply to make it happen." -ForegroundColor Yellow
}
Write-Host ""
