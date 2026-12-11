# AGENTS.md

Guidance for AI coding agents working in this repo, `unraid-nvr-footage-retention`: **NVR Footage Retention**
(plugin name `nvr-footage-retention`), an Unraid plugin that keeps the folder an NVR backs up to within limits (folder
size, free space on its disk, maximum age) by deleting the oldest recordings first, except what is marked Keep.
It is published as an **Unraid Community Applications (CA) app**: users install and update it from the Apps tab, so
every change ships to people's servers through the listing (see [Community Applications](#community-applications)).
See `README.md` for what it does for users. The plugin name is in every path on the server (config, state, logs)
and in the package name. It was `footage-retention` until 2026-12-03: `scripts/migrate`, run by the .plg on install,
moves that name's settings over and removes the old plugin. The page and display name changed with it, from
`FootageRetention.page` (/Settings/FootageRetention) and "Footage Retention" to `NVRFootageRetention.page`
(/Settings/NVRFootageRetention) and "NVR Footage Retention".

## Layout

```
nvr-footage-retention.plg     plugin manifest: version, pkgURL, pkgMD5, CHANGES, install/remove scripts
build.sh                  packages source/nvr-footage-retention/ into nvr-footage-retention-<version>-noarch.txz
source/nvr-footage-retention/ files installed onto Unraid, mirroring their target paths
  usr/local/emhttp/plugins/nvr-footage-retention/
    NVRFootageRetention.page Settings -> User Utilities page (Menu="Utilities"); URL is /Settings/NVRFootageRetention
    include/exec.php      JSON backend for the page (status, jobs, tree, scan, delete-items, ...)
    include/media.php     streams one video or picture from a job's folder for the preview player (byte ranges)
    include/common.php    paths, job defaults, read_conf and job_dir, shared by exec.php and media.php
    include/validate.php  the PHP validators, job_problem and valid_item (tests/parity.sh uses them)
    scripts/migrate       moves the settings of the old name (footage-retention); run by the .plg
    event/starting        emhttp runs it as the array starts: `array-starting` notes the time (START_WAIT)
    scripts/nvr-footage-retention  the engine (bash + gawk); linked to /usr/local/sbin/nvr-footage-retention by the .plg
    README.md             description shown on Unraid's Plugins page
tests/                    run.sh (entry point), container.sh, smoke.sh, parity.sh, page.test.js
ca_profile.xml            Community Applications: the repository's profile (CA reads this repo as a template repo)
plugins/nvr-footage-retention.xml  Community Applications: the plugin's listing; its PluginURL must equal the .plg's pluginURL
icon.svg                  the icon the CA profile and listing use
docs/screenshots/         README and CA listing screenshots, taken with made-up demo data, never a user's own
.claude/agents/release-manager.md   release workflow (version bump, build, tag, GitHub release)
```

Runtime files on the server (not in the repo):

| Path | What |
|---|---|
| `/boot/config/plugins/nvr-footage-retention/jobs/<job>.cfg` | one file per job |
| `/boot/config/plugins/nvr-footage-retention/state/<job>.state` | last result, last purge and footage statistics (STAT_*) |
| `/boot/config/plugins/nvr-footage-retention/keep/<job>.list` | kept items: paths relative to the resolved DIR, one a line, written by `keep` |
| `/boot/config/plugins/nvr-footage-retention/time-formats.list` | the user's own recording time formats: `name<TAB>format` a line, written by the page (`save-formats`) |
| `/boot/config/plugins/nvr-footage-retention/nvr-footage-retention.cron` | written by `apply-schedule`, merged by `update_cron` |
| `/var/run/nvr-footage-retention/<job>.lock` | `flock` lock: one run or preview per job; the page reads it to show "running" |
| `/var/run/nvr-footage-retention/<job>.scan`, `.plan` | the last scan (sorted file list) and the files a run will delete |
| `/var/run/nvr-footage-retention/array-started` | when the array last started (written by `event/starting`); checks wait for their folder until START_WAIT minutes after it |
| `/var/run/nvr-footage-retention/<job>.out`, `.mode` | output of the last run or preview started from the page, and which it was |
| `/var/log/nvr-footage-retention.log` | the plugin's log (RAM, last 2000 lines); also syslog, tag `nvr-footage-retention` |

## How a run works

`nvr-footage-retention run <job>`: take the job's lock (a scheduled run while one is going is skipped), then
`prepare`: `job_problem`, `resolve_dir` (disk mounted, folder exists, symlinks resolved, result still below a
disk under `/mnt`), `scan`, `compute_stats`, `make_plan`. Then delete the plan's files one by one, remove empty
folders older than `EMPTY_DIR_MINUTES`, write the state file and notify.

- `scan`: `find -mount -type f` (never follows links, never crosses into another mount) piped through gawk, which
  works out each file's key (recording time: from the name in the job's TIME_FORMAT, then a `YYYY-MM-DD` in the
  path, then mtime; see README), then `sort -z` by key and mtime. Records are NUL-terminated and tab-separated:
  `key, mtime, bytes on disk (%b*512), deletable (1 = matches MATCH), path relative to DIR`.
- `make_plan`: NEED = bytes to free (size limit and free-space limit, each with HEADROOM_PCT), AGE_CUT and
  KEEP_CUT from the day settings. Walks the scan oldest first, taking deletable files that aren't protected
  (key within KEEP_DAYS, mtime within MIN_FILE_AGE, or kept: the path or one of its folders is in the keep list)
  until NEED is met and the age cutoff is passed. SHORT = what was needed but only protected files could have given.
- Time formats: TIME_FORMAT names a format, built in (`builtin_format` in the script, BUILTIN_FORMATS in
  common.php: keep them the same) or the user's own (`format_pattern`, `time_formats()`). A format is literal text and
  `{YYYY}`-style tokens (`valid_time_format`, a validator under parity); scan's gawk turns it into a regex. `auto`
  (format "") keeps the older built-in rules.
- Unreadable names: scan also writes `$RUN_DIR/<job>.scan.unread` (count of footage, matching MATCH and not hidden,
  whose name gave no time; then up to 5 example paths). compute_stats reads it into STAT_UNREAD; `run` keeps
  LAST_UNREAD and `unread_notice` logs and delivers (as UNREAD_NOTIFY: error = alert, info = normal, none) only when it
  changes from 0. It bypasses JOB_NOTIFY. The files still run, ordered by folder date or mtime.
- Kept items: `keep <job> add|remove --from-file` (the page's `keep-items`) edits the list. `add` takes the job's
  lock and checks each path like `delete` (valid_item, no links, resolved inside DIR), stores it as scan lists it,
  and drops entries a newly kept folder covers. `delete` skips kept items and folders holding any; REMOVE_EMPTY
  leaves a kept empty folder. The list is read as data (`load_keep`, `keep_list` in common.php), never sourced.
- Results: `ok`; `short`, a warning (a limit can't be met: only protected footage is left); `failed`, an error
  (prepare failed, or files couldn't be deleted). Logged as `warning: ...` and `error: ...` (the page colours them).
  `notify alert` on the change into `failed`, `notify warning` on the change into `short`, `notify cleared` on the
  change back to ok, never on every check; `normal` is a purge. JOB_NOTIFY lists the kinds a job sends:
  error (alert), warning, recovery (cleared), purge (normal), comma-separated, or none; default error,warning. The
  older errors|warnings|all values still mean error / error,warning / all four (valid_notify, RE_NOTIFY).
- Logging: `logq LEVEL msg` / `log LEVEL msg` (log also prints), LEVEL error|warning|purge|info, filtered by
  LOG_LEVEL (errors|warnings|purges|all, default purges) from the global `$CFG_DIR/nvr-footage-retention.cfg`
  (GLOBAL_DEFAULTS in common.php; the page saves it with `save-settings`). LOG_CLEAR_HOURS (1, 6, 12, 24 = the default, 0 = never):
  `apply-schedule` adds a cron line running `clear-log` on that schedule (`log_clear_cron`), and save-settings re-runs
  `apply-schedule` when it changes. `clear-log` removes the entries older than LOG_CLEAR_DAYS (1, 5 = the default,
  10, 30; 0 = all of them).
- Delivery: `notify` filters by JOB_NOTIFY, then `deliver` routes by the global NOTIFY_ROUTE: `unraid` passes the
  importance alone; `custom` passes `-i "<importance> <mask>"` (Unraid's overrule: 1 browser, 2 email, 4 agents)
  from NOTIFY_ERROR/WARNING/RECOVER (cleared)/INFO (purges), skips a 0 mask; email goes to Unraid's own recipients. `notify-test KIND` uses the same path.
- Crashes: `run` sets an EXIT trap once it holds the lock. If the check ends non-zero before `RUN_DONE=1`
  (an unexpected failure under `set -e`, or HUP/INT/TERM), it's recorded as failed, logged and alerted once.
  `$RUN_DIR/<job>.running` holds the start time while a check runs: left behind (SIGKILL), the next check logs
  it; still locked after STUCK_MINUTES, the skipped check alerts once (`<job>.stuck`). `scan` tolerates find's
  non-zero exit (files vanishing mid-listing).
- `run` skips quietly (exit 0, state untouched, logged once via `$RUN_DIR/array-stopped`) unless var.ini says
  `mdState="STARTED"`; `preview`, `scan` and `delete` refuse. `array_started` in common.php is the PHP twin.
  Without var.ini (the test container) the array counts as started; tests point FOOTAGE_RETENTION_VAR_INI at a fake.
- After the array starts, disks and pools may still be mounting. `wait_for_folder` (in `run`, before `prepare`):
  until START_WAIT minutes (global, default 10, 0 = off) after `$RUN_DIR/array-started`, a `resolve_dir` failure
  is waited out, looking every WAIT_STEP seconds (tests shrink it with FOOTAGE_RETENTION_WAIT_STEP); after that,
  `prepare` fails as usual and the error says how long it waited. No marker (installed with the array running) = no wait.
- `preview` is the same up to the plan, then prints it; it updates the STAT_* values but not the last result.

## Rules

### Never delete what isn't old footage in the job's folder
- Deleting by hand (`delete`, from Browse) checks every path with `valid_item`, refuses links, and requires the
  resolved path to be inside DIR and not DIR itself; folders lose only regular files on the same mount (`find -mount`).
  `media.php` serves files under the same rule, read-only, video and image types only.
- Every deletion goes through `prepare` first. Never add a code path that deletes without `resolve_dir`.
- Only files listed by `scan` under the resolved DIR are deleted, as `$DIR/<relative path>`. Keep `find -mount`
  and `-type f`; never follow symlinks (`-L`).
- Protection (KEEP_DAYS by recording time, MIN_FILE_AGE by mtime, kept items by path) must apply in every mode.
- Test destructive changes against throwaway folders (`tests/smoke.sh` makes its own), never a user's footage.

### Nothing site-specific is hardcoded
No disk, pool, share or path names in code, defaults, examples or CHANGES. Disks come from what is mounted under `/mnt`.

### Job IDs and names
A job's ID (`JOB`: lowercase letters, digits, `-`, `_`) is its file name in `jobs/`, `state/`, `keep/` and
`/var/run/nvr-footage-retention/`, its schedule line and its command-line argument, so it never changes after the
job is created (exec.php's save-job makes a new job's ID from its name, unique with `-2`, `-3`). `NAME` is the job's
display name, editable at any time: the page, the log lines (`[name]`) and the notification subjects show it (the
script's `LABEL`, falling back to the ID when `NAME` is empty, as for jobs made before names existed). Show
people the name, and use the ID for files, API calls (`JOB=`) and the command line.

### Global schedule and notifications
`SCHEDULE=global` and `JOB_NOTIFY=global` make a job use `GLOBAL_SCHEDULE` / `GLOBAL_NOTIFY` from the global
settings (new jobs from the page default to both). `apply-schedule` writes one `run-global` cron line when any enabled
job is on the global schedule, and none of their own; `run-global` runs each such job as a separate `run` process
(so one failing, broken or locked job can't stop the round) under `global.lock`, so rounds never overlap. Global jobs
with invalid settings are still run, so their error is recorded and notified. Saving `GLOBAL_SCHEDULE` from the page
re-runs `apply-schedule`.

### Adding a job setting means touching all of these
1. `JOB_KEYS`, `job_defaults` and `job_problem` in `scripts/nvr-footage-retention`.
2. `JOB_DEFAULTS` in `include/exec.php` and `job_problem` in `include/validate.php`.
3. The editor form and `openEditor()` defaults in `NVRFootageRetention.page`.
4. The jobs table in `README.md`, and a check in `tests/smoke.sh` or `tests/container.sh`.

### Config file format
`KEY="value"`, one per line. Both the script (`parse_conf`) and PHP (`read_conf`) **parse** it with the same
regex, accepting only known keys. Never `source`/`.` it, and never `eval` it. Values must not contain `"` or
newlines (both writers reject them). The validators (job ID, job name, disk, folder, cron, file patterns, integers)
must stay identical in the script and `validate.php`: `tests/parity.sh` checks it; add cases there when you
change one. PHP patterns that check a whole value end in `$/D`.

### webGUI / PHP
- Any request that changes something must be a POST carrying `csrf_token` (`$var['csrf_token']`, injected into the page).
- Keep all CSS scoped under `#nvr-footage-retention`, and JS inside the page's IIFE.
- The page has `Markdown="false"`. Icon is `video-camera` in both the page and the .plg.

### Styling: the Unraid plugin style guide
The page's look and behaviour (layout, cards, form fields, settings sections with Apply/Reset, the attached editor,
menus, dialogs, tooltips, status, drag-to-reorder) follow the
[Unraid plugin style guide](https://github.com/maxandcheeses/unraid-style-guide), which was written from this
plugin. Read it before changing the page's styling, and keep the page consistent with it. Its kit uses `#my-plugin`
and `mp-` where this page uses `#nvr-footage-retention` and `fr-`. When work here produces a reusable pattern, fixes a
bug in something the guide also has, or teaches a fact about Unraid's webGUI, update the guide too, following its
AGENTS.md (generic, nothing from this plugin or anyone's server).

### The .plg must stay valid XML
`build.sh` checks this. Never write a literal `<` or `&` in CHANGES text.

### MD5 and builds
A macOS build has a different MD5 from the release workflow's GNU tar build. For local testing put the local
build's MD5 in `pkgMD5`; for a release, leave `pkgMD5` to the workflow. The `.txz` is gitignored.

## Checks before finishing

```bash
tests/run.sh          # shellcheck, PHP syntax, page JS, versions, then the container suite (needs Docker)
./build.sh            # also validates the .plg XML
```

`tests/smoke.sh <disk>` (as root, on a real server or in the container) tests the installed plugin end to end
with throwaway data only: a `frtest-<pid>` folder on the disk and `frt-*` jobs with no schedule and no
notifications. It refuses to start if old test data exists and removes everything it made on exit. Ask the user
before running it on their server:
`ssh root@<unraid> 'cat > /tmp/smoke.sh && bash /tmp/smoke.sh <disk>; rm -f /tmp/smoke.sh' < tests/smoke.sh`

## Testing on a real Unraid server

`update_cron` merges only the cron files of plugins listed in `/var/log/plugins`, which the plugin manager writes
after the install script ends; the .plg re-runs it in the background once the plugin is listed. Check
`/etc/cron.d/root` after a first install.

`plugin install <file.plg>` uses a `.txz` already in `/boot/config/plugins/nvr-footage-retention/` if its MD5
matches, so you can test without a release:

```bash
scp nvr-footage-retention-<ver>-noarch.txz root@<unraid>:/boot/config/plugins/nvr-footage-retention/
scp nvr-footage-retention.plg root@<unraid>:/tmp/ && ssh root@<unraid> plugin install /tmp/nvr-footage-retention.plg
```

Safe on real data: `list`, `status`, `check`, `preview` (deletes nothing). `run` deletes: ask first.

## Community Applications

This plugin is an Unraid Community Applications app. CA reads this repo as a template repository: `ca_profile.xml`
(the author profile) and `plugins/nvr-footage-retention.xml` (the listing: name, overview, category, icon,
screenshots, support link). Users install from the Apps tab, which fetches the `.plg` from its `pluginURL` (the raw
file on `main`); Unraid then offers updates whenever `main`'s `.plg` has a newer `version`. So:

- Whatever is on `main` in the `.plg` is live for every user: never push a `.plg` whose `version`, `pkgURL` or
  `pkgMD5` points at a release that doesn't exist yet. Push the version bump with its tag, and let the Release
  workflow set `pkgMD5`; a local build's MD5 must never be committed.
- Keep `pluginURL` in the `.plg`, `<PluginURL>` in the listing and the file names as they are: changing them breaks
  installs and updates for existing users.
- The listing's text, icon and screenshots are user-facing: update them when what they describe changes
  (screenshots use demo data only, never a user's own). Keep `<MinVer>` true to the oldest Unraid it works on.
- The `support` attribute on the `.plg` and `<Support>` in the listing must point to the same place (now the GitHub
  issues; a forum thread if one is made).
- CA's moderators review plugins: keep the plugin within the CA rules (no telemetry, nothing downloaded at run
  time, nothing outside its own paths changed).

## Issues and project board

This repo and the GitHub Project [[Unraid] NVR Footage Retention](https://github.com/users/maxandcheeses/projects/3)
(user project 3) belong to each other, one to one: the project is linked to this repo and no other, and it holds only
this repo's issues and PRs. Add new issues here to that project
(`gh project item-add 3 --owner maxandcheeses --url <issue-url>`), never to another project, and never link another
repo or add another repo's items to it.

## Git and releases

Dated versions (`YYYY.MM.DD`, then `.1`, `.2`). Follow `.claude/agents/release-manager.md`. Keep `version`
in the `.plg` and `VERSION` in `build.sh` in step. Never force-push or rewrite tags. CI (`ci.yml`) runs
`tests/run.sh` and the build; `release.yml` builds the release `.txz` on a `v*` tag, sets `pkgMD5` on `main` and
publishes the GitHub Release.

**Every release has release notes.** Write them as the new version's entry at the top of `<CHANGES>` in the `.plg`
(`###<version>`, then bullets): what changed for users since the last release (from `git log <last-tag>..HEAD`),
in plain words, no literal angle brackets. That one entry is the release notes everywhere: Unraid shows it on the
Plugins page and in the update dialog, and `release.yml` publishes it as the GitHub Release's notes. After the
workflow runs, check the release has them (`gh release view v<version>`).
