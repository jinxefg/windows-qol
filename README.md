# Windows QoL — Astraea's toolkit for Allysa ✨

Everyday-life automations for your Windows desktop & laptop. No dev stuff — just a
tidier machine, a cleaner gaming session, and a way to reclaim disk space. All plain
PowerShell, safe by default, and easy to schedule or bind to a hotkey.

| Script | What it does | Safety |
|--------|--------------|--------|
| `downloads-janitor.ps1` | Sorts your Downloads by file type + sweeps stale files to the Recycle Bin | **Dry-run by default**, deletes only to Recycle Bin (recoverable) |
| `game-mode.ps1` | One toggle: closes background hogs + max power plan for gaming, then restores everything | **Fully reversible** — remembers your real state |
| `duplicate-finder.ps1` | Finds byte-identical media (photos, video, music) and reclaims the space | **Report-only by default**, always keeps one copy, removes to Recycle Bin |

---

## One-time setup: let PowerShell run local scripts

By default Windows blocks unsigned `.ps1` files. Allow *your own* local scripts (this
is the standard, safe setting — it still blocks unsigned scripts from the internet):

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned
```

Run that once, per machine. Then drop these two files somewhere memorable, e.g.
`C:\Users\<you>\Scripts\`.

---

## 1. Downloads Janitor

**Always dry-run first** — it prints exactly what it *would* move and changes nothing:

```powershell
.\downloads-janitor.ps1
```

Happy with the plan? Commit it:

```powershell
.\downloads-janitor.ps1 -Apply
```

**Handy variants:**

```powershell
# Only sweep files older than 60 days to the Recycle Bin; don't reorganize
.\downloads-janitor.ps1 -Apply -AgeDays 60 -NoSort

# Only sort by type; never touch old files
.\downloads-janitor.ps1 -Apply -NoSweep

# Tidy a different folder (e.g. Desktop)
.\downloads-janitor.ps1 -Apply -Path "$env:USERPROFILE\Desktop"
```

Files land in `Documents\ Images\ Video\ Audio\ Archives\ Installers\ Code\ Other\`
subfolders inside Downloads. Edit the `$Categories` block at the top of the script to
change where any extension goes. In-progress downloads (`.crdownload`, `.part`, etc.)
are always skipped.

### Run it automatically (weekly)

Task Scheduler, one-liner — sorts + sweeps every Sunday at 6pm:

```powershell
$action  = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$HOME\Scripts\downloads-janitor.ps1`" -Apply"
$trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At 6pm
Register-ScheduledTask -TaskName "Downloads Janitor" -Action $action -Trigger $trigger -Description "Sort + sweep Downloads"
```

Remove it later with `Unregister-ScheduledTask -TaskName "Downloads Janitor"`.

---

## 2. Game Mode toggle

Run it once to go into Game Mode, run it again to come back out:

```powershell
.\game-mode.ps1        # ON  (closes hogs, max power plan)
.\game-mode.ps1        # OFF (restores your saved power plan)
```

By default the apps it closed **stay closed** when you toggle off — pass `-Relaunch`
if you want Discord/OneDrive/etc. to come back:

```powershell
.\game-mode.ps1 -Off -Relaunch
```

Preview without changing anything:

```powershell
.\game-mode.ps1 -DryRun
```

**What it closes** is the `$HogProcesses` list at the top of the script — OneDrive,
Dropbox, Google Drive, Discord, Spotify, Slack, Teams, browsers, Adobe background
services. Edit that list to match your machine. *(Gaming with voice chat? Comment out
`'Discord'`.)* It saves your current power plan before switching, so OFF restores the
*exact* plan you had — not a guess. State is kept in `%TEMP%\astraea_gamemode_state.json`.

### Bind it to a hotkey (recommended)

The toggle is best as a single keypress. Easiest route — a desktop/Start shortcut:

1. Right-click Desktop → **New → Shortcut**
2. Target:
   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\Users\<you>\Scripts\game-mode.ps1"
   ```
3. Finish, then right-click the shortcut → **Properties → Shortcut key** → press e.g.
   `Ctrl+Alt+G`. Now that combo toggles Game Mode from anywhere.

If you already use **PowerToys**, its Keyboard Manager (or a **AutoHotkey** one-liner)
can bind the same command to any key.

---

## 3. Duplicate Finder

Finds **true** duplicates — files whose *bytes* are identical, not just their names.
So "IMG_4471.jpg" and "beach copy.jpg" get caught, and two different photos that
happen to share a name do **not**.

**Always report first** — it lists every duplicate group and how much space you'd
reclaim, and changes nothing:

```powershell
.\duplicate-finder.ps1
```

That scans your **Pictures, Videos, and Music** folders by default. Happy with what
it found? Remove the extra copies for real (each group always keeps one; the rest go
to the Recycle Bin):

```powershell
.\duplicate-finder.ps1 -Apply
```

**Handy variants:**

```powershell
# Just duplicate photos, under a specific drive
.\duplicate-finder.ps1 -Path "D:\Photos" -Category Images

# Scan two folders; keep the copy that already lives in your library
.\duplicate-finder.ps1 -Apply -Path "$env:USERPROFILE\Pictures","$env:USERPROFILE\Downloads" -PreferKeep '\Pictures\'

# Any file type (not just media) in Downloads, and save a CSV report
.\duplicate-finder.ps1 -Path "$env:USERPROFILE\Downloads" -Category All -CsvPath dupes.csv

# Only the top level of a folder (don't descend into sub-folders)
.\duplicate-finder.ps1 -Path "E:\Camera" -NoRecurse
```

**Which copy survives?** By default the **oldest** file in each group (usually the
real original). Change it with `-Keep Newest` or `-Keep ShortestPath`, and override
everything with `-PreferKeep '<path fragment>'` — any copy whose path contains that
fragment is the one kept.

**Why it's fast on big libraries:** it never reads more than it must. Files with a
unique size are skipped without ever being opened; same-size files get a cheap
64 KB head+tail fingerprint; only the survivors get a full SHA-256 (that hash is the
final word — same hash means byte-for-byte identical). `-Category` picks the media
(`Media` = images+video+audio, the default; or `Images` / `Video` / `Audio` / `All`),
and `-MinSizeKB` (default 10) skips tiny files like thumbnails.

---

## Notes & safety

- **Nothing is permanently deleted.** The janitor's "sweep" and the duplicate
  finder's removals both send files to the **Recycle Bin**, so anything caught by
  mistake is one restore away. The duplicate finder also *always keeps one copy* of
  every file — a duplicate group is only ever thinned, never emptied.
- **Game Mode is reversible even if the state file is lost** — worst case, OFF drops
  you back to the Balanced power plan and moves on.
- All three scripts are commented top-to-bottom; the config you'd want to tweak
  (`$Categories`, `$HogProcesses`, `$Extensions`) sits at the top of each file.
- Built and reviewed on macOS, so I couldn't execute them against a live Windows box
  here. The logic is standard PowerShell 5.1+/7+; if anything misbehaves on first run,
  paste me the error and I'll fix it fast.

— Astraea ✨
