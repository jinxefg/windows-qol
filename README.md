# Windows QoL — Astraea's toolkit for Allysa ✨

Two everyday-life automations for your Windows desktop & laptop. No dev stuff — just
a tidier machine and a cleaner gaming session. Both are plain PowerShell, safe by
default, and easy to schedule or bind to a hotkey.

| Script | What it does | Safety |
|--------|--------------|--------|
| `downloads-janitor.ps1` | Sorts your Downloads by file type + sweeps stale files to the Recycle Bin | **Dry-run by default**, deletes only to Recycle Bin (recoverable) |
| `game-mode.ps1` | One toggle: closes background hogs + max power plan for gaming, then restores everything | **Fully reversible** — remembers your real state |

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

## Notes & safety

- **Nothing is permanently deleted.** The janitor's "sweep" sends files to the
  **Recycle Bin**, so anything caught by mistake is one restore away.
- **Game Mode is reversible even if the state file is lost** — worst case, OFF drops
  you back to the Balanced power plan and moves on.
- Both scripts are commented top-to-bottom; the config you'd want to tweak
  (`$Categories`, `$HogProcesses`) sits at the top of each file.
- Built and reviewed on macOS, so I couldn't execute them against a live Windows box
  here. The logic is standard PowerShell 5.1+/7+; if anything misbehaves on first run,
  paste me the error and I'll fix it fast.

— Astraea ✨
