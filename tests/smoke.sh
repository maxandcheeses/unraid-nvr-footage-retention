#!/bin/bash
# End-to-end test of the installed plugin with throwaway data only, on a real Unraid server (as root) or in the
# test container:   tests/smoke.sh <disk or pool>
# Creates /mnt/<disk>/frtest-<pid>/ with fake recordings named like UniFi Protect's, and frt-* jobs with
# notifications off and no schedule. Never touches other jobs or folders; removes everything it made on exit.
set -u
DISK=${1:?usage: smoke.sh <disk or pool>}
FR=/usr/local/emhttp/plugins/nvr-footage-retention/scripts/nvr-footage-retention
CFG=/boot/config/plugins/nvr-footage-retention
[ -x "$FR" ] || { echo "plugin not installed"; exit 2; }
grep -q " /mnt/$DISK " /proc/mounts || { echo "/mnt/$DISK is not mounted"; exit 2; }
if ls -d /mnt/"$DISK"/frtest-* >/dev/null 2>&1 || ls "$CFG"/jobs/frt-*.cfg "$CFG"/keep/frt-*.list >/dev/null 2>&1; then
  echo "old test data exists (/mnt/$DISK/frtest-* or $CFG/jobs/frt-*.cfg): remove it first"; exit 2; fi
BASE=frtest-$$
ROOT=/mnt/$DISK/$BASE
export FOOTAGE_RETENTION_GB_BYTES=1000000   # limits in the test are in MB
restore_formats() {  # puts back the user's own time formats, saved before the test wrote its own
  [ -n "${TF_MADE:-}" ] || return 0
  if [ -n "$TF_SAVED" ]; then mv -f "$TF_SAVED" "$CFG/time-formats.list"; else rm -f "$CFG/time-formats.list"; fi
  TF_MADE=""
}
cleanup() { rm -rf "$ROOT"; restore_formats; rm -f "$CFG"/jobs/frt-*.cfg "$CFG"/state/frt-*.state "$CFG"/keep/frt-*.list /var/run/nvr-footage-retention/frt-*; "$FR" apply-schedule >/dev/null 2>&1; }
trap cleanup EXIT

PASS=0 FAIL=0
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); printf '  PASS  %s\n' "$name"; else FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$name"; fi; }

# clip <days ago> <hours earlier> [mtime]: a 1 MB recording made then, named as UniFi Protect names them, in its
# dated folder; its modified time is the recording time unless given.
clip() {
  local t; t=$(( $(date +%s) - $1 * 86400 - $2 * 3600 ))
  local dir name; dir="$ROOT/UniFi/UniFi-Protect_$(date -d "@$t" +%Y-%m-%d)"
  name="Front Door  $(date -d "@$t" '+%-m-%-d-%Y, %-I.%M.%S%P') PST - $(date -d "@$((t + 20))" '+%-m-%-d-%Y, %-I.%M.%S%P') PST.mp4"
  mkdir -p "$dir"; head -c 1000000 /dev/urandom > "$dir/$name"
  touch -d "@${3:-$t}" "$dir/$name"
  echo "$dir/$name"
}
job() {  # name settings...
  local n=$1; shift
  { printf 'DISK="%s"\nFOLDER="%s/UniFi"\nSCHEDULE="disabled"\nJOB_NOTIFY="none"\n' "$DISK" "$BASE"; printf '%s\n' "$@"; } > "$CFG/jobs/$n.cfg"
}
count() { find "$ROOT/UniFi" -type f -name '*.mp4' | wc -l; }
make_set() {  # days 0-9, three clips a day (1, 5 and 9 hours before that day's now), plus extras
  rm -rf "$ROOT"; local d h
  for d in 0 1 2 3 4 5 6 7 8 9; do for h in 1 5 9; do clip $d $h >/dev/null; done; done
  LATE=$(clip 8 2 "$(( $(date +%s) - 3600 ))")       # recorded 8 days ago, uploaded an hour ago
  WRITING=$(clip 9 3 "$(date +%s)")                   # old name, still being written
  echo notes > "$ROOT/UniFi/notes.txt"; touch -d '-40 days' "$ROOT/UniFi/notes.txt"
  mkdir -p "$ROOT/UniFi/old-empty"; touch -d '-2 hours' "$ROOT/UniFi/old-empty"
  mkdir -p "$ROOT/UniFi/new-empty"
}
mkdir -p "$CFG/jobs"

echo "== maximum age"
make_set
job frt-age 'MAX_AGE_DAYS="5"' 'MATCH="*.mp4"'
check "check accepts the job"                      bash -c "$FR check frt-age | grep -qx ok"
check "preview deletes nothing"                    bash -c "$FR preview frt-age >/dev/null && test \$(find '$ROOT/UniFi' -name '*.mp4' | wc -l) = 32"
check "preview lists 16 files"                     bash -c "$FR preview frt-age | grep -q 'Would delete: 16 file'"
check "run succeeds"                               "$FR" run frt-age
check "16 old clips deleted, 16 left"              test "$(count)" = 16
check "late upload deleted (age is from the name)" test ! -e "$LATE"
check "file still being written kept"              test -e "$WRITING"
check "non-matching file kept"                     test -e "$ROOT/UniFi/notes.txt"
check "empty folder older than an hour removed"    test ! -e "$ROOT/UniFi/old-empty"
check "new empty folder kept"                      test -d "$ROOT/UniFi/new-empty"
check "result ok in the state file"                grep -q '^LAST_RESULT="ok"' "$CFG/state/frt-age.state"
check "last purge recorded"                        grep -q '^LAST_PURGE_SUMMARY="deleted 16 file' "$CFG/state/frt-age.state"
check "second run deletes nothing"                 bash -c "$FR run frt-age | grep -q 'within limits'"

echo "== recording time formats"
TF_SAVED=""; [ ! -e "$CFG/time-formats.list" ] || { TF_SAVED="$CFG/time-formats.list.$BASE"; cp -p "$CFG/time-formats.list" "$TF_SAVED"; }
TF_MADE=1
rm -rf "$ROOT"; mkdir -p "$ROOT/UniFi"
tf_clip() {  # days ago: a clip named the way another NVR might (cam_DD.MM.YYYY-HHhMMmSSs), modified 3 hours ago
  local t f; t=$(( $(date +%s) - $1 * 86400 ))
  f="$ROOT/UniFi/cam_$(date -d "@$t" +%d.%m.%Y-%Hh%Mm%Ss).mp4"
  head -c 100000 /dev/urandom > "$f"; touch -d '-3 hours' "$f"; echo "$f"
}
OLD1=$(tf_clip 9); OLD2=$(tf_clip 7); NEW1=$(tf_clip 1)
job frt-fmt0 'MAX_AGE_DAYS="5"'
check "UniFi format doesn't read them: nothing due"  bash -c "$FR preview frt-fmt0 | grep -q 'nothing to delete'"
printf 'cams-eu\tcam_{DD}.{MM}.{YYYY}-{hh}h{mm}m{ss}s\n' > "$CFG/time-formats.list"
job frt-fmt 'MAX_AGE_DAYS="5"' 'TIME_FORMAT="cams-eu"'
check "check accepts a job using the user's format"   bash -c "$FR check frt-fmt | grep -qx ok"
check "with it, the 2 old clips are due"              bash -c "$FR preview frt-fmt | grep -q 'Would delete: 2 file'"
"$FR" run frt-fmt >/dev/null
check "and a run deletes just those"                  bash -c "test ! -e '$OLD1' && test ! -e '$OLD2' && test -e '$NEW1'"
rm -rf "$ROOT"; mkdir -p "$ROOT/UniFi"
for d in 9 1; do t=$(( $(date +%s) - d * 86400 )); p="$ROOT/UniFi/$(date -d "@$t" +%Y/%m/%d/%H)"; mkdir -p "$p"
  head -c 100000 /dev/urandom > "$p/clip.mp4"; touch -d '-3 hours' "$p/clip.mp4"; done
job frt-fmtp 'MAX_AGE_DAYS="5"' 'TIME_FORMAT="iso-folders"'
printf 'iso-folders\t{YYYY}/{MM}/{DD}/{hh}\n' > "$CFG/time-formats.list"
check "a format with / reads the folders"             bash -c "$FR preview frt-fmtp | grep -q 'Would delete: 1 file'"
job frt-fmtx 'MAX_AGE_DAYS="5"' 'TIME_FORMAT="no-such-format"'
check "check refuses an unknown format"               bash -c "$FR check frt-fmtx 2>&1 | grep -q \"time format 'no-such-format' doesn't exist\""
check "and a run fails without deleting"              bash -c "! $FR run frt-fmtx >/dev/null 2>&1; test -e '$p/clip.mp4'"
restore_formats

echo "== size limit"
make_set
job frt-size 'SIZE_LIMIT_GB="20"' 'HEADROOM_PCT="10"' 'KEEP_DAYS="0"'
"$FR" run frt-size >/dev/null
# 33 MB in the folder (32 clips + a tiny file): down to 18 MB (20 less 10%), so 15 or 16 clips deleted, oldest first.
check "folder is under the limit less headroom"   test "$(du -sm --apparent-size "$ROOT/UniFi" | cut -f1)" -le 18
check "newest clips kept"                          test "$(find "$ROOT/UniFi/UniFi-Protect_$(date +%Y-%m-%d)" -name '*.mp4' | wc -l)" -ge 1
check "oldest folder emptied first"                test "$(find "$ROOT/UniFi" -path "*$(date -d '-9 days' +%Y-%m-%d)*" -name '*.mp4' ! -path "$WRITING" | wc -l)" = 0

echo "== keep the last days"
make_set
job frt-keep 'SIZE_LIMIT_GB="1"' 'KEEP_DAYS="3"'
"$FR" run frt-keep >/dev/null
check "clips from the last 3 days kept"            test "$(find "$ROOT/UniFi" -name '*.mp4' -newermt '-3 days' ! -path "$WRITING" ! -path "$LATE" | wc -l)" -ge 9
check "result is over limit"                       grep -q '^LAST_RESULT="short"' "$CFG/state/frt-keep.state"
check "summary says what is protected"             grep -q 'from the last 3 day' "$CFG/state/frt-keep.state"

echo "== modified time ordering"
make_set
job frt-mtime 'MAX_AGE_DAYS="5"' 'AGE_FROM="mtime"' 'MATCH="*.mp4"'
"$FR" run frt-mtime >/dev/null
check "late upload kept (uploaded an hour ago)"    test -e "$LATE"

echo "== refusals"
job frt-none
check "a job without limits is refused"            bash -c "! $FR check frt-none"
job frt-bad 'MAX_AGE_DAYS="2"' 'KEEP_DAYS="3"'
check "max age not above kept days is refused"     bash -c "! $FR check frt-bad"
make_set; ln -s /tmp "$ROOT/UniFi/escape"
printf 'DISK="%s"\nFOLDER="%s/UniFi/escape"\nMAX_AGE_DAYS="1"\nKEEP_DAYS="0"\nSCHEDULE="disabled"\nJOB_NOTIFY="none"\n' "$DISK" "$BASE" > "$CFG/jobs/frt-link.cfg"
touch -d '-30 days' /tmp/frt-keepme-$$
check "a folder that links out of /mnt is refused" bash -c "! $FR run frt-link"
check "nothing outside was deleted"                test -e /tmp/frt-keepme-$$
rm -f /tmp/frt-keepme-$$
printf 'DISK="%s"\nFOLDER="%s/nosuch"\nMAX_AGE_DAYS="5"\nSCHEDULE="disabled"\nJOB_NOTIFY="none"\n' "$DISK" "$BASE" > "$CFG/jobs/frt-gone.cfg"
check "a missing folder fails the run"             bash -c "! $FR run frt-gone"
check "and is recorded as failed"                  grep -q '^LAST_RESULT="failed"' "$CFG/state/frt-gone.state"

echo "== delete by hand (Browse)"
make_set
job frt-hand 'MAX_AGE_DAYS="30"'
D1=$(date -d '-9 days' +%Y-%m-%d)
ONE=$(clip 7 1); ONE=${ONE#"$ROOT/UniFi/"}
mkdir -p "$ROOT/outside"; echo keep > "$ROOT/outside/keep.mp4"; ln -s "$ROOT/outside" "$ROOT/UniFi/link"
NDAY=$(find "$ROOT/UniFi/UniFi-Protect_$D1" -type f | wc -l)
L=$(mktemp)
printf '%s\0' "UniFi-Protect_$D1" "$ONE" "../outside/keep.mp4" "/etc/hostname" "link" "link/keep.mp4" "." "a/../../outside" > "$L"
OUT=$("$FR" delete frt-hand --from-file "$L" 2>&1)
check "scan lists the folder"                      bash -c "$FR scan frt-hand | grep -q 'file(s)'"
check "a whole folder is deleted"                  test ! -e "$ROOT/UniFi/UniFi-Protect_$D1"
check "a single file is deleted"                   test ! -e "$ROOT/UniFi/$ONE"
check "other footage is left"                      test -d "$ROOT/UniFi/UniFi-Protect_$(date +%Y-%m-%d)"
check "a path with .. is refused"                  grep -q 'skipped (not a path inside the folder): ../outside/keep.mp4' <<<"$OUT"
check "an absolute path is refused"                grep -q 'skipped (not a path inside the folder): /etc/hostname' <<<"$OUT"
check "a link is refused"                          grep -q 'skipped (a link): link' <<<"$OUT"
check "a path through a link is refused"           grep -q 'skipped (outside the folder): link/keep.mp4' <<<"$OUT"
check "the folder itself is refused"               grep -q 'skipped (not a path inside the folder): \.$' <<<"$OUT"
check "nothing outside the folder was deleted"     test -e "$ROOT/outside/keep.mp4"
check "the deletion is logged"                     grep -q "deleted by hand: $((NDAY + 1)) file" /var/log/nvr-footage-retention.log
check "statistics updated after deleting"          grep -q "^STAT_FILES=\"$(find "$ROOT/UniFi" -type f | wc -l)\"" "$CFG/state/frt-hand.state"
rm -f "$L"

echo "== kept items"
make_set
job frt-kept 'MAX_AGE_DAYS="5"' 'MATCH="*.mp4"'
KF=$(clip 7 2); KF=${KF#"$ROOT/UniFi/"}                 # a kept file
KD=$(clip 9 2); KD=$(dirname "${KD#"$ROOT/UniFi/"}")      # a kept folder of old footage
OTHER=$(clip 6 3)                                       # old footage that isn't kept
NKD=$(find "$ROOT/UniFi/$KD" -type f | wc -l)
mkdir -p "$ROOT/UniFi/kept-empty"; touch -d '-2 hours' "$ROOT/UniFi/kept-empty"
L=$(mktemp)
printf '%s\0' "$KF" "$KD/" "kept-empty" "../outside" "nosuch.mp4" > "$L"
OUT=$("$FR" keep frt-kept add --from-file "$L" 2>&1)
check "keep lists what was kept"                   bash -c "$FR keep frt-kept | grep -qxF '$KD' && $FR keep frt-kept | grep -qxF '$KF'"
check "a path with .. isn't kept"                  grep -q 'skipped (not a path inside the folder): ../outside' <<<"$OUT"
check "a missing file isn't kept"                  grep -q 'skipped (no longer there): nosuch.mp4' <<<"$OUT"
check "preview mentions the kept items"            bash -c "$FR preview frt-kept | grep -q '^Kept: *3 '"
"$FR" run frt-kept >/dev/null
check "a kept file survives the purge"             test -e "$ROOT/UniFi/$KF"
check "a kept folder keeps all its footage"        test "$(find "$ROOT/UniFi/$KD" -type f | wc -l)" = "$NKD"
check "old footage that isn't kept is deleted"     test ! -e "$OTHER"
check "a kept empty folder isn't removed"          test -d "$ROOT/UniFi/kept-empty"
check "other empty folders still are"              test ! -e "$ROOT/UniFi/old-empty"
printf '%s\0' "$KF" "$(dirname "$KF")" > "$L"
OUT=$("$FR" delete frt-kept --from-file "$L" 2>&1)
check "delete by hand refuses a kept file"         grep -qF "skipped (kept): $KF" <<<"$OUT"
check "and a folder holding one"                   grep -qF "skipped (holds kept items): $(dirname "$KF")" <<<"$OUT"
check "so it is still there"                       test -e "$ROOT/UniFi/$KF"
sed -i 's/^MATCH=.*/SIZE_LIMIT_GB="1"/' "$CFG/jobs/frt-kept.cfg"; echo 'KEEP_DAYS="0"' >> "$CFG/jobs/frt-kept.cfg"
"$FR" run frt-kept >/dev/null
check "over a limit only kept footage could meet"  grep -q '^LAST_RESULT="short"' "$CFG/state/frt-kept.state"
check "says the rest is kept"                      grep -q 'still being written, or kept' "$CFG/state/frt-kept.state"
INSIDE=$(find "$ROOT/UniFi/$KD" -type f | head -n 1); INSIDE=${INSIDE#"$ROOT/UniFi/"}
printf '%s\0' "$KF" "$INSIDE" > "$L"
OUT=$("$FR" keep frt-kept remove --from-file "$L" 2>&1)
check "stop keeping a file"                        grep -qF "no longer kept: $KF" <<<"$OUT"
check "not one inside a kept folder"               grep -qF "skipped (inside a kept folder" <<<"$OUT"
"$FR" run frt-kept >/dev/null
check "once no longer kept it is purged"           test ! -e "$ROOT/UniFi/$KF"
printf '%s\0' "$KD" "kept-empty" > "$L"; "$FR" keep frt-kept remove --from-file "$L" >/dev/null
check "the list is removed once empty"             test ! -e "$CFG/keep/frt-kept.list"
rm -f "$L"

echo "== schedule"
job frt-cron 'MAX_AGE_DAYS="5"'; sed -i 's/^SCHEDULE=.*/SCHEDULE="*\/10 * * * *"/' "$CFG/jobs/frt-cron.cfg"
"$FR" apply-schedule >/dev/null
check "scheduled job in cron"                      grep -q '^\*/10 \* \* \* \* .* run frt-cron ' "$CFG/nvr-footage-retention.cron"
check "unscheduled job not in cron"                bash -c "! grep -q ' run frt-age ' '$CFG/nvr-footage-retention.cron'"
check "broken job not in cron"                     bash -c "! grep -q ' run frt-none ' '$CFG/nvr-footage-retention.cron'"

echo; echo "smoke: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
