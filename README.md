# Windows QoL — Astraea's toolkit for Allysa ✨

Everyday-life automations for your Windows desktop & laptop. No dev stuff — just a
tidier machine, a cleaner gaming session, reclaimed disk space, and organized photos.
All plain PowerShell, safe by default, and easy to schedule or bind to a hotkey.

| Script | What it does | Safety |
|--------|--------------|--------|
| `downloads-janitor.ps1` | Sorts your Downloads by file type + sweeps stale files to the Recycle Bin | **Dry-run by default**, deletes only to Recycle Bin (recoverable) |
| `game-mode.ps1` | One toggle: closes background hogs + max power plan for gaming, then restores everything | **Fully reversible** — remembers your real state |
| `duplicate-finder.ps1` | Finds byte-identical media (photos, video, music) and reclaims the space | **Report-only by default**, always keeps one copy, removes to Recycle Bin |
| `big-file-finder.ps1` | Surfaces your biggest space hogs with size, age + last-opened — so you know what's safe to clear | **Report-only**; clearing is gated behind a staleness filter |
| `photo-organizer.ps1` | Sorts photos/videos into `Year\Month` folders by the date the shot was *taken* (EXIF) | **Dry-run by default**, only ever moves/copies — **never deletes** |
| `startup-auditor.ps1` | Lists everything that launches at login/boot (Run keys, Startup folders, logon tasks) and toggles any one off/on | **Report-only**; toggling is reversible (same flags Task Manager uses), never deletes |
| `folder-shortcut-sweeper.ps1` | Clears dead `.lnk` shortcuts (missing targets) + completely empty folders left after uninstalls | **Dry-run by default**, removes only to Recycle Bin (recoverable) |

---

## One-time setup: let PowerShell run local scripts

By default Windows blocks unsigned `.ps1` files. Allow *your own* local scripts (this
is the standard, safe setting — it still blocks unsigned scripts from the internet):

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned
```

Run that once, per machine. Then drop these files somewhere memorable, e.g.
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

## 4. Big File Finder

Find out what's actually eating your disk. **Report-only** — it never changes anything
unless you deliberately ask:

```powershell
.\big-file-finder.ps1
```

That lists the 30 biggest files (≥100 MB) across your user profile, each with its
**size**, **age** (days since modified), and **last-opened** (days since read). The
combo is the point: a huge file you opened yesterday is probably something you want; a
huge file you haven't touched in a year is a far safer thing to clear.

**Handy variants:**

```powershell
# The 50 biggest files over 500 MB on the D: drive
.\big-file-finder.ps1 -Path "D:\" -Top 50 -MinSizeMB 500

# Big videos / disk images not modified in 6 months — report only
.\big-file-finder.ps1 -Extension .mp4,.mkv,.iso -OlderThanDays 180

# Save the full list to a spreadsheet
.\big-file-finder.ps1 -Top 0 -CsvPath hogs.csv
```

**Clearing files is deliberately gated.** `-Apply` sends files to the Recycle Bin, but
it *refuses* to run on size alone — because your biggest files are often ones you want
(games, videos, projects). You must narrow it with a staleness filter first:

```powershell
# Recycle big files you haven't modified OR opened in a year
.\big-file-finder.ps1 -OlderThanDays 365 -NotOpenedDays 365 -Apply
```

(Use `-Force` to override the guard and clear purely by size — only when you mean it.)

> **Last-opened caveat:** Windows often disables last-access-time tracking by default,
> so the "OPENED" column can just mirror the modified date. The script flags this when
> it looks unreliable. `-OlderThanDays` (modified time) is always dependable; treat
> `-NotOpenedDays` as a hint. To turn real tracking on (admin, going forward):
> `fsutil behavior set DisableLastAccess 0`.

---

## 5. Photo Organizer

Sorts your photos (and optionally videos) into dated `Year\Month` folders using the
date each shot was **actually taken** — read from the photo's EXIF data, not the file's
copy date. **Always dry-run first** — it prints the whole plan and changes nothing:

```powershell
.\photo-organizer.ps1
```

Happy with the plan? Commit it:

```powershell
.\photo-organizer.ps1 -Apply
```

That organizes your Pictures library **in place** into e.g. `2023\07`. Files with no
readable EXIF date (screenshots, most PNGs/HEIC/RAW, videos) fall back to the earliest
file timestamp — every row shows which date source was used (`exif` vs `file`), so you
can trust the result. It's **idempotent**: a photo already in its correct dated folder
is left alone, so you can re-run it after adding new photos.

**Handy variants:**

```powershell
# Copy a camera dump into a tidy dated tree on E:, keeping the originals
.\photo-organizer.ps1 -Source "D:\Camera Dump" -Dest "E:\Photos" -Copy -Apply

# Photos AND videos, folders named like 2023\07-July
.\photo-organizer.ps1 -Include Both -Scheme 'Year\MonthName' -Apply

# Just one folder per year
.\photo-organizer.ps1 -Scheme 'Year' -Apply
```

**It never deletes.** `-Apply` only *moves* files (or *copies* with `-Copy`); the worst
case is a photo sitting in a different folder, one move away from undone. Name clashes
are auto-resolved (`photo (1).jpg`, `(2)`…).

---

## 6. Startup Auditor

See *everything* that launches when you log in or boot — not just the Startup folder,
but the Registry Run keys and the scheduled tasks that modern apps hide their autostart
in. **Report-only** by default:

```powershell
.\startup-auditor.ps1
```

Each entry shows `[ON]`/`[off]`, its name, and what it actually runs, grouped by source
(HKCU Run, HKLM Run, Startup folders, logon/boot tasks). Windows' own `\Microsoft\`
tasks are hidden by default (dozens of internals you won't touch) — add
`-IncludeMicrosoftTasks` to see them.

**Turn something off — reversibly:**

```powershell
.\startup-auditor.ps1 -Disable "Spotify"    # off at next login
.\startup-auditor.ps1 -Enable  "Spotify"    # back on
```

Name-matching is a case-insensitive substring; if it's ambiguous the script lists the
candidates and asks you to be specific. **Nothing is deleted.** For Run keys and
Startup-folder items it writes the *exact same enable/disable flag Task Manager uses*
(`...\Explorer\StartupApproved\*`), so your original command is untouched, the item
shows as "Disabled" in Task Manager, and you can flip it back either here or there.
Scheduled tasks use `Disable-ScheduledTask` / `Enable-ScheduledTask`.

**Handy variants:**

```powershell
# Only show entries mentioning "update"
.\startup-auditor.ps1 -Name update

# Dump the whole audit to a spreadsheet
.\startup-auditor.ps1 -CsvPath startup.csv
```

> **Admin note:** reporting needs no special rights. Changing an **HKLM** (all-users)
> entry or a system scheduled task needs an **admin** PowerShell — the script tells you
> when, instead of failing quietly. Your own (HKCU) entries toggle without elevation.

---

## 7. Empty-Folder & Broken-Shortcut Sweeper

Clears the litter that uninstalls and cleanups leave behind: **dead `.lnk` shortcuts**
whose target no longer exists, and **folders that have gone completely empty**.
**Always dry-run first** — it lists what it *would* remove and changes nothing:

```powershell
.\folder-shortcut-sweeper.ps1
```

Happy with the list? Send it to the Recycle Bin:

```powershell
.\folder-shortcut-sweeper.ps1 -Apply
```

By default it sweeps a **safe clutter set** — Desktop, Downloads, Documents, and your
Start Menu shortcuts — the places this junk actually collects. It skips hidden/system
folders and app-data locations (`AppData`, `Windows`, `$Recycle.Bin`, `.git`,
`node_modules`, OneDrive) so nothing an app relies on gets touched, and it never
removes a folder you pointed it at — only empty folders *inside* it.

**Handy variants:**

```powershell
# Only sweep empty folders, on the D: drive
.\folder-shortcut-sweeper.ps1 -Path "D:\" -NoShortcuts -Apply

# Only hunt broken shortcuts (Desktop + Downloads + Start Menu)
.\folder-shortcut-sweeper.ps1 -NoEmptyFolders

# Count a folder as empty even if it only holds desktop.ini / Thumbs.db
.\folder-shortcut-sweeper.ps1 -IgnoreJunk
```

**What counts as "broken":** only a shortcut whose target is a real **local** path
that's missing. Shortcuts with no target (Microsoft Store / MSI apps) and ones pointing
at a **network** path are left alone — they can't be verified safely.

> **Removable-drive caveat:** a shortcut to a file on a USB stick or external drive
> that's currently **unplugged** will look "broken" (its target isn't found). It's
> dry-run first for exactly this reason — eyeball the list before `-Apply`. Reconnect
> the drive and the shortcut reads as fine again.

**Empty folders** are reported as the **top of each empty branch** — one line covers a
whole empty sub-tree, and removing it takes the empty children with it.

---

## Notes & safety

- **Nothing is permanently deleted.** The janitor's "sweep", the duplicate finder's
  removals, the big-file finder's `-Apply`, and the sweeper's `-Apply` all send items to
  the **Recycle Bin**, so anything caught by mistake is one restore away. The duplicate
  finder also *always keeps one copy* of every file — a group is only ever thinned, never emptied.
- **The photo organizer never deletes at all** — it only moves or copies.
- **The big-file finder won't clear files on size alone** — `-Apply` requires a
  staleness filter (or an explicit `-Force`), so "big" is never mistaken for "junk".
- **The startup auditor never deletes a startup entry** — disabling writes the same
  reversible on/off flag Task Manager uses; your original command stays put.
- **The sweeper only touches empty folders and truly-dead shortcuts** — it skips
  hidden/system and app-data paths, and never removes a folder you pointed it at.
- **Game Mode is reversible even if the state file is lost** — worst case, OFF drops
  you back to the Balanced power plan and moves on.
- All seven scripts are commented top-to-bottom; the config you'd want to tweak
  (`$Categories`, `$HogProcesses`, `$Extensions`, `$ImageExt`, `$RunKeys`,
  `$ExcludeFragments`) sits at the top of each file.
- Built and reviewed on macOS, so I couldn't execute them against a live Windows box
  here. The logic is standard PowerShell 5.1+/7+; if anything misbehaves on first run,
  paste me the error and I'll fix it fast.

— Astraea ✨
