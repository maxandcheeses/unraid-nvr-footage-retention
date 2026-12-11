# NVR Footage Retention for Unraid

Many NVRs and camera systems can copy recordings to a NAS share, but never delete them, so the share fills
up and the copies stop. UniFi Protect's backup to an SMB share is one. NVR Footage Retention watches such a folder
and deletes the oldest recordings first, by the recording time in their names, when the folder passes a size
limit, the disk runs low on free space, or footage passes a maximum age.

Recent footage and anything you mark **Keep** are never deleted, and **Preview** shows what a check would delete
before it does. **Browse** lets you look through the recordings, play them in the browser, and keep or delete
them by hand.

![Jobs: each card shows the folder against its limits, the footage kept and the last check](docs/screenshots/jobs.png)

| Browse the recordings | Preview a clip |
|---|---|
| ![Browse: the folder's recordings by day and camera, with kept items marked](docs/screenshots/browse.png) | ![The preview player](docs/screenshots/preview.png) |
| **Edit a job** | **Test a recording time format** |
| ![The job editor](docs/screenshots/editor.png) | ![Recording time formats, with a format tested on a folder](docs/screenshots/time-formats.png) |

*Screenshots show example data.*

## Install

From **Apps** (Community Applications), search for *NVR Footage Retention*. Or Plugins → Install Plugin, and paste:

```
https://raw.githubusercontent.com/maxandcheeses/unraid-nvr-footage-retention/main/nvr-footage-retention.plg
```

Then open **Settings → User Utilities → NVR Footage Retention** and add a job. When you save a new job, the plugin
runs a Preview straight away, so you see what it would delete before anything is deleted.

## Jobs

One job watches one folder and everything in it. The basic settings are on the form. **Advanced** is folded
away and seldom needs changing.

| Setting | Default | What it does |
|---|---|---|
| Job name | (none) | Any text (up to 80 characters, no quotes); change it whenever you like. A new job also gets an ID made from its name (for example `front-cameras`), which never changes: it names the job's files and is what the [command line](#command-line) takes. Hover a job's name on its card to see it. |
| Enabled | Yes | No disables the job: the schedule doesn't run it and its Run button is off; Preview still works. **Disable** and **Enable** in the job's ⋮ menu change just this. A job that needs attention can be enabled (Enable shows red, with an info icon): it stays red and still isn't run until fixed, but sends its error notifications again. Disabling such a job (its Disable says so) turns its error notifications off. |
| Folder | (none) | The folder the recordings are written to, `/mnt/<disk or pool>/<folder>`: click the box to browse, or type the path. Free space is measured on that disk or pool. A `/mnt/user/<share>/...` path works too. UniFi Protect makes a folder named `UniFi` inside the share it backs up to (with a `UniFi-Protect_YYYY-MM-DD` folder per day in it): choose that `UniFi` folder. |
| **Limits** | | Tick one or more. When any is reached, the oldest footage is deleted until none is. |
| Folder size | off | The most the folder may hold, in GB or TB (decimal, as Unraid shows sizes). Everything in the folder counts. |
| Free space on the disk | off | At least this much free, as a % of the disk or in GB. Useful when other things share the disk. |
| Maximum age | off | Footage older than this many days is deleted, even when there is room. |
| Always keep the last | 1 day | Footage recorded this recently is never deleted, whatever the limits say. If a limit still can't be met, that's a warning instead. 0 = no protection. |
| Check | Global schedule | How often the limits are checked: the [global schedule](#global-schedule), a preset, a cron expression, or never (Run only). A check that finds nothing to delete only lists the folder. |
| Notifications | Use the global notifications | Which kinds the job sends: the global ones, or its own choice of Errors, Warnings, Back to normal, Purges (any or none). See [Notifications](#notifications). |
| *Advanced:* Headroom | 5% | Once a size or free-space limit is reached, delete until this far past it (5% below an 800 GB limit is 760 GB), so a purge isn't needed at every check. |
| *Advanced:* Recording time from | The file name | See [Which footage is oldest](#which-footage-is-oldest). |
| *Advanced:* Time format in names | The first in the list | How the recording time is written in this NVR's names: a built-in format or one of your own (see below). **Add a format...** at the end of the list opens Settings, Recording time formats, with a new row to write one; once applied, the editor picks it. |
| *Advanced:* Names it can't read | Notify as an error | When a check finds footage (files matching the patterns, hidden ones aside) whose name the time format can't read: notify as an error, as information, or not. The job still runs, ordering those files by a date in their folders, else their modified time. Sent once when it starts, whatever *Notifications* says; the card shows the count. |
| *Advanced:* Only delete files matching | (all files) | Wildcards matched against file names, one per line, e.g. `*.mp4`. Other files are never deleted, but still count towards the folder size. |
| *Advanced:* Empty folders | Removed after 1 hour | Folders left empty are removed once they have been empty for this many hours (0 = at the next check), since the NVR may have just made one. The watched folder itself is always kept. |

## Which footage is oldest

By default a file's recording time is read from its name, which is the most accurate. NVRs that upload over
the network write files late and out of order, and an upload held up by an outage can arrive days late, so a
file's modified time says when it arrived, not when it was recorded. The plugin tries, in order:

1. the date and time in the file name, in the job's **Time format in names**;
2. a `YYYY-MM-DD` date in the file name or any of its folders (`UniFi-Protect_2026-12-02/...`), as midnight;
3. the file's modified time.

Files are then sorted by that time, oldest first (and by modified time where two are equal).

**Settings, Recording time formats** lists the formats a job can pick:

| Format | Written | Example |
|---|---|---|
| Date and time with dashes | `{YYYY}-{MM}-{DD}_{hh}-{mm}-{ss}` | `2026-12-02_20-22-57` |
| Digits only | `{YYYY}{MM}{DD}_{hh}{mm}{ss}` | `20261202_202257` |
| ISO 8601 | `{YYYY}-{MM}-{DD}T{hh}:{mm}:{ss}` | `2026-12-02T20:22:57` |
| Dahua (FTP) | `{YYYY}-{MM}-{DD}/{*}/{*}/{*}/{hh}.{mm}.{ss}` | `2026-12-02/001/dav/20/20.22.57-20.37.57[M][0@0][0].dav` |
| Frigate | `{YYYY}-{MM}-{DD}/{hh}/{*}/{mm}.{ss}` | `2026-12-02/20/front/22.57.mp4` (date and hour from the folders; Frigate writes UTC times, so protection by recent days is off by your time zone's offset) |
| Reolink (FTP) | `{YYYY}{MM}{DD}{hh}{mm}{ss}` | `Driveway_00_20261202202257.mp4` |
| UniFi Protect | `{M}-{D}-{YYYY}, {h}.{mm}.{ss}{ap}` | `12-2-2026, 8.22.57pm` |
| Any built-in format | | any of the formats above that are in the file name, with some leeway in the separators (for testing a folder; not offered in the job editor) |

Add your own there for another NVR, or if a format changes. Your own formats are listed first, above the built-in
ones; drag them by their grip to put them in your order (Apply saves it), which the job editor's list follows. A format a job uses can't be removed or renamed (pick
another in the job first). If one goes missing anyway (`time-formats.list` edited by hand or lost), its jobs need attention.
A job that needs attention (a settings problem shown on its card) stays enabled but acts as if disabled: nothing
schedules or runs it until it is fixed. It sends an error notification when the problem is found, and a reminder each
time the plugin loads (every boot, install or update), if its notifications include errors. A disabled job sends
neither: disabling it stops the reminders. Write how the time appears in a name, with
`{YYYY}` year, `{MM}` or `{M}` month, `{DD}` or `{D}` day (two digits, or one or two), `{hh}` or `{h}` hour,
`{mm}` minutes, `{ss}` seconds, `{ap}` am/pm and `{*}` for any other text; everything else is matched as written
(letters, digits, spaces and `. _ , : / @ ( ) + = # - [ ]`). A year, month and day are required; a missing time is
midnight. A format with a `/` is read from the file's path, so folders count: `{YYYY}/{MM}/{DD}/{hh}` reads
`2026/12/02/20/clip.mp4`. The table shows an example of each. **Test** tries a format (yours as typed, before
**Apply**) on the folder chosen above the table (click to browse; a job's folder or any folder on a disk or pool): it shows **Passed** when the format reads the
recording time from the name of every file (hidden files and folders, starting with `.`, are ignored) and
**Failed** otherwise, listing the files it couldn't read, which would fall back to a folder date or their
modified time. Testing **Any built-in format** also tests each built-in format, so their buttons show which of them read
the folder. It deletes nothing. A format a job uses can't be removed.

The time zone in a name (`PST`) is ignored. Recording times are taken as the server's local time, which only
matters when they are compared with **Maximum age** and **Always keep the last**, and then by a few hours at
most. Set **Recording time from** to *Modified time only* for a folder whose names hold no dates. A date read
from a name more than a day in the future is treated as a misread, and the modified time is used instead.

## Safety

- Only files inside the job's folder are deleted, and only regular files: symbolic links aren't followed, and
  other disks mounted inside the folder are skipped. The folder must be at least one level below a disk or pool,
  and a folder that resolves (through links) to anywhere outside `/mnt` is refused.
- A file modified in the last 15 minutes is never deleted, since it may still be being written.
- Footage from the last **Always keep the last** days is never deleted.
- Files and folders marked **Keep** in Browse are never deleted, by a purge or by hand (see [Browse](#browse-and-preview)).
- A missing folder or unmounted disk fails the check and deletes nothing.
- **Preview run** (in a job's ⋮ menu, with Edit, Duplicate, Disable or Enable, and Delete) shows the folder's usage, which limits are reached and every file a check would delete now,
  without deleting anything.

## Log

The log at the bottom of the page (also in the system log) is shared by all jobs. **Log** next to it sets what
goes in it:

| Log | Records |
|---|---|
| Errors | errors only |
| Errors and warnings | also warnings |
| Errors, warnings and purges (default) | also each purge, each delete from Browse, and checks pausing while the array is stopped |
| Everything | also every check that found nothing to do, and changes to what is kept |

It keeps the last 2,000 lines; **Clear log** empties it (the system log is untouched). **Clear the log** removes old entries on a
schedule of its own: every hour, 6, 12 or 24 hours (on the hour, counted from midnight; every 24 hours unless
changed, at midnight), or never. **Entries older than** says which: those older than 1, 5, 10 or 30 days (5 unless
changed), or any age (the whole log).

**Footage preview** on the main page sets, for all jobs, how far the player's back and forward buttons skip (default 5
seconds) and whether a clip starts playing when it opens (default on; off, it opens paused on its first frame, though
automatic play still plays the next clip when one ends), and whether the player opens muted (default yes). Its
**Keyboard shortcuts** line opens a grid of the player's keys: click one and press the new key (a key already in use
moves to the other action), or **Use the defaults**. Esc always closes the player.

Each section under Settings (Notifications, Browse, Footage preview, Recording time formats, Log) has its own
**Apply** and **Reset**: a change takes effect only when you click Apply, and Reset puts back what is saved.

## Global schedule

**Global schedule** under Settings sets one schedule (every 15 minutes unless changed, or never) and one choice of
notification kinds (errors and warnings unless changed) that jobs can use instead of their own: new jobs use both.
A single cron line checks every enabled job on the global schedule, one after another. Each job runs on its own, so
one that fails, has broken settings or is still running from before doesn't stop the others (its own error is
reported as usual). A round that is still going when the next one is due is skipped.

## Notifications

There are two kinds of problem, and the log marks them `error:` and `warning:` (in red and yellow on the page):

- **Error**: a check failed (the folder is missing, or the settings are wrong) or files couldn't be deleted.
  Sent as an Unraid alert.
- **Warning**: a limit is reached but the only footage left is protected (from the last *Always keep* days, or
  still being written), so the folder stays over it. Sent as an Unraid warning.

Each job ticks which kinds it sends: **Errors** and **Warnings** (the default), **Back to normal** (an error or
warning has cleared) and **Purges** (a check deleted footage). Errors and warnings are reported once, when they start,
not at every check while it lasts.

**Where they go** is set once for all jobs, in the **Notifications** section of the page:

- **Use Unraid's notification settings** (the default): each kind goes where Unraid's Settings -> Notifications
  sends that importance (errors are Unraid alerts, warnings warnings, back to normal and purges notices). The grid
  shows what that is, read-only.
- **Choose here**: tick, for errors, warnings, back to normal (a problem has cleared) and purges, which of **Browser** (the webGUI pop-up),
  **Email** and **Agents** (Unraid's notification agents: whichever chat and push services you've enabled
  there) get them. Untick all three and
  that kind isn't sent at all. Email goes to the recipients set in Unraid.
- **Test** sends a test notification of that kind the way it will be delivered (unsaved changes are applied first).

Email and the agents themselves (the mail server, webhooks, tokens) are set up in Unraid's
Settings -> Notifications.

Checks only run while the array is started; while it's stopped they're skipped without an error (the log
notes it once) and the page says so.

Disks and pools can take a few minutes to mount after the array starts. For **Array start → Wait for a job's
folder** on the main page (10 minutes unless changed; Don't wait turns it off) after the array starts, a check that
finds its disk not mounted, or its folder not there yet, waits for it, looking again every 15 seconds, instead of
failing. If the folder is still missing when that time is up, the check fails as usual and says how long it waited.

## The job card

Each job's card shows:

- **Folder**: the path, the limits and the schedule.
- **Space**: the folder's size against its size limit, and the disk's free space (the line marks the free-space minimum).
- **Footage**: how many days of footage the folder holds (oldest to newest), about how much is recorded a day
  (the last 7 days' average), and how many days of footage the limits leave room for at that rate.
- **Last check** and **Last purge**: when, the result and what was deleted.

Footage statistics are updated by each check and each Preview. Free space is live.

**Duplicate** in a job's ⋮ menu opens Add job with that job's settings filled in, except its name and folder,
which the new job needs its own of (kept items aren't copied either).

Drag a card by its ☰ handle to change the order of the jobs (or focus the handle and press Up or Down); the order is
saved, and new jobs go at the bottom. Reordering is off while a job is being edited.

## Browse and preview

**Browse** on a job's card opens its folder as a tree. Opening it (or **Refresh**) lists the folder afresh.

- Folders show their total size, how many files they hold and the dates of their recordings; files show their size
  and recording time, oldest first. Files that don't match the job's file patterns are shown faded.
- Click a folder's name or arrow to open it. **Expand all** opens every folder (each level loads as it opens);
  **Collapse all** closes them.
- Tick files or folders to select them (or click anywhere on the row that doesn't do something else: its date, size
  or the space between); a ticked folder includes everything in it. Unticking something inside a
  ticked folder unselects only the folder: everything else in it stays selected. A folder with only some of its
  contents selected shows a part-ticked box; clicking it
  unselects everything under it. **Select all** ticks everything, **Select none** clears it. **Delete selected** permanently deletes the selection after asking. It deletes only
  regular files inside the job's folder (never through links or into other disks), then the folders left empty.
  *Always keep the last* doesn't apply here: you chose the files.
- **Keep** marks the selection as kept: no purge deletes it, whatever the limits say, and Delete refuses it too. A kept
  folder covers everything in it, including recordings written to it later. Kept rows show a lock (faded inside a
  kept folder), and a folder holding kept items shows how many and their
  size. Hovering over a kept file or folder shows
  **Stop keeping** next to its lock; hovering over a folder holding kept items shows **Stop keeping all**, for
  everything kept inside it (then **Undo** on the folder keeps them all again). The **N kept** link at the bottom,
  next to the selection, switches **Show** to **Only kept** (click it
  again for everything); there, kept items no longer in the folder are listed too, each with **Stop keeping**.
  **Stop keeping** in the footer does the same for the selection. After any Stop keeping, the row shows **Undo**
  where Stop keeping was (until Browse closes), which keeps it again.
  Kept footage still counts towards the folder size: if a limit can only be met by deleting it, the check warns
  instead. Items are kept by path, so one renamed or moved outside the plugin is no longer kept (the list shows it
  as not found).
- **Sort** lists the oldest recordings first (files by recording time, folders by name) or the newest first. Two
  mixed orders sort the job folder's own folders one way and everything inside them the other way, sub-folders and
  files alike: **Oldest folders, newest inside** (the oldest day first, say, with its latest clips at the top) and
  **Newest folders, oldest inside**. Browse opens in the order set by **Browse → Sort by default** on the main page
  (oldest first unless changed). The player's previous and next follow the order shown.
- **Show** filters the tree: **All**, **Only kept** (kept items, and the folders that lead to them), or **Hide kept**.
  It only hides rows: folder sizes and counts still include everything. **Select all** and **Expand all** act on what
  is showing.
- Right-click a file or folder (on a phone or tablet: press and hold it) for a menu that acts on that one item: **Preview** (videos and pictures), **Open/Close
  folder**, **Keep** or **Stop keeping**, and **Delete** (asks first). What can't apply is
  greyed out, with the reason in its tooltip; **Keep** and **Stop keeping** have tooltips saying what they do (an item kept with its folder, say). Arrow keys move through the menu; Esc closes it.
- **Preview** on a folder plays every video in it, sub-folders included, one after another in the order **Sort**
  shows, with automatic play on. Previous and Next move through them; keep and
  delete work as for a single clip.
- Rest the pointer on a video's or picture's icon for half a second to see its first frame; moving straight on to
  another icon shows that one at once.
- Click the name to open it in the player: a scrubber (click or drag; hover shows the time), play/pause, skip back
  and forward, previous and next clip in the same folder, a speed menu (0.25x to 16x), playing the next clip
  automatically (off each time the player opens), loop (repeats the clip, starting it if it is stopped; turns
  automatic play off while on), mute, full screen, keep or stop keeping the clip, and delete (asks first; the player moves on to the next clip).
- How far skipping goes is set under **Footage preview** on the main page (5 seconds unless changed). The menu beside the
  speed changes it for the rest of the Browse session.
- In full screen the video fills the screen and the controls float over it: they fade after a few seconds of playing
  without the mouse moving, or at once with the eye button or H; moving the mouse or tapping the video brings them back.
- Keys: Space play/pause, Left/Right skip back/forward, [ and ] skip less/more, Home/End, Up/Down speed, N/B
  next/previous clip, M mute, L loop, F full screen, H hide the controls, U keep or stop keeping, Delete, Esc close (the default keys: change them under Footage preview → Keyboard shortcuts).
  Clips are streamed as they play; a video in a codec the browser can't decode (H.265/HEVC in some browsers) shows a
  message instead.

On a phone, Browse fills the screen and each row shows its whole name, with its date and size below; links that
appear on hover with a mouse (**Stop keeping**, **Stop keeping all**) are always shown on a touch screen.

## Command line

```
nvr-footage-retention list               all jobs with their folder, schedule and last result
nvr-footage-retention status <job>       one job in detail, with its footage statistics
nvr-footage-retention check <job>        validate a job's settings and folder
nvr-footage-retention preview <job>      show what a check would delete now (--all lists every file); deletes nothing
nvr-footage-retention run <job>          check the limits now and delete what they call for
nvr-footage-retention scan <job>         list the folder again (what Browse shows); deletes nothing
nvr-footage-retention delete <job> --from-file FILE
                                     delete the paths in FILE (NUL-separated, relative to the folder)
nvr-footage-retention keep <job> [list | add|remove --from-file FILE]
                                     list the kept items, or keep or stop keeping the paths in FILE
nvr-footage-retention run-global         check every enabled job on the global schedule (what its cron line runs)
nvr-footage-retention apply-schedule     rewrite the cron file from all jobs
```

`<job>` is the job's ID (shown when you hover its name on the card, and first in `list`), not its name.

The log is on the plugin's page and in `/var/log/nvr-footage-retention.log` (also syslog, tag `nvr-footage-retention`).

## Files

| Path | What |
|---|---|
| `/boot/config/plugins/nvr-footage-retention/jobs/<job>.cfg` | a job's settings |
| `/boot/config/plugins/nvr-footage-retention/state/<job>.state` | its last result and footage statistics |
| `/boot/config/plugins/nvr-footage-retention/keep/<job>.list` | its kept files and folders, one path (relative to the folder) a line |
| `/boot/config/plugins/nvr-footage-retention/nvr-footage-retention.cron` | the schedule, merged into cron by Unraid |

Removing the plugin keeps the jobs, so a reinstall picks them up. It never touches footage.

## Support the project

If the plugin saves you some disk space and some worry, you can buy me a coffee:

[![Buy me a coffee](https://img.buymeacoffee.com/button-api/?text=Buy%20me%20a%20coffee&emoji=%F0%9F%A4%96&slug=maxwellluong&button_colour=FFDD00&font_colour=000000&font_family=Cookie&outline_colour=000000&coffee_colour=ffffff)](https://www.buymeacoffee.com/maxwellluong)

## License

Copyright (C) 2026 Maxwell Luong. NVR Footage Retention is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by the Free Software Foundation, either
version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be
useful, but WITHOUT ANY WARRANTY; see [LICENSE](LICENSE) for the full text.
