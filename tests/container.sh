#!/bin/bash
# shellcheck disable=SC2016  # $... in single quotes is PHP code, on purpose
# Runs inside a disposable Debian container (tests/run.sh starts it): installs the plugin's files where Unraid
# has them, fakes the parts of Unraid the plugin uses (a mounted pool, the notify script), then runs
# tests/smoke.sh and the container-only checks below. Refuses to run anywhere else.
set -u
[ -f /.dockerenv ] || [ "${FOOTAGE_RETENTION_TEST_CONTAINER:-}" = 1 ] || { echo "only for the test container: use tests/run.sh" >&2; exit 2; }
REPO=${1:-/repo}
P=/usr/local/emhttp/plugins/nvr-footage-retention
CFG=/boot/config/plugins/nvr-footage-retention
FR=$P/scripts/nvr-footage-retention

echo "== setting up a fake Unraid"
if ! { apt-get -qq update >/dev/null && apt-get -qq install -y php-cli gawk util-linux procps >/dev/null 2>&1; }; then echo "apt failed"; exit 2; fi
mkdir -p /usr/local/emhttp/plugins $CFG/jobs /mnt/testpool
cp -a "$REPO/source/nvr-footage-retention$P" /usr/local/emhttp/plugins/
mount -t tmpfs -o size=100m testpool /mnt/testpool || { echo "mount failed (needs --privileged)"; exit 2; }
mkdir -p /usr/local/emhttp/webGui/scripts
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> /tmp/notify.log\n' > /usr/local/emhttp/webGui/scripts/notify
chmod +x /usr/local/emhttp/webGui/scripts/notify

status=0
for f in "$P"/include/*.php; do php -l "$f" >/dev/null || { echo "PHP syntax error in $f"; status=1; }; done
echo; echo "######## smoke test (same as on a real server)"
bash "$REPO/tests/smoke.sh" testpool || status=1

echo; echo "######## container-only checks"
PASS=0 FAIL=0
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); printf '  PASS  %s\n' "$name"; else FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$name"; fi; }
php_get()  { (cd $P/include && php -r '$_SERVER["REQUEST_METHOD"]="GET"; $_GET=$_REQUEST=json_decode($argv[1],true); include "exec.php";' "$1"); }
php_post() { (cd $P/include && php -r '$_SERVER["REQUEST_METHOD"]="POST"; $_POST=$_REQUEST=json_decode($argv[1],true); include "exec.php";' "$1"); }
sent() { : > /tmp/notify.log; "$FR" "$@" >/dev/null 2>&1; sleep 0.5; cat /tmp/notify.log; }   # notify runs detached
W=/mnt/testpool/cams

echo "== free space limit"
mkdir -p $W; for i in $(seq 1 60); do head -c 1000000 /dev/urandom > "$W/clip-$i.mp4"; touch -d "-$((61 - i)) days" "$W/clip-$i.mp4"; done
printf 'DISK="testpool"\nFOLDER="cams"\nFREE_MIN="50"\nFREE_UNIT="pct"\nKEEP_DAYS="0"\nAGE_FROM="mtime"\nSCHEDULE="disabled"\nJOB_NOTIFY="all"\n' > $CFG/jobs/ct.cfg
"$FR" run ct >/dev/null
check "disk is at least 50% free afterwards"       test "$(df --output=pcent /mnt/testpool | tail -1 | tr -dc 0-9)" -le 50
check "newest clip kept"                           test -e "$W/clip-60.mp4"
check "oldest clip deleted"                        test ! -e "$W/clip-1.mp4"

echo "== notifications"
check "purge notified with Everything        " grep -q 'NVR Footage Retention: ct purged old footage' <<<"$(head -c 40000000 /dev/zero > $W/fill.bin; touch -d '-90 days' $W/fill.bin; sent run ct)"
check "notification links to the plugin page"     grep -q -- '-l /Settings/NVRFootageRetention' /tmp/notify.log
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="errors"/; s/^FOLDER=.*/FOLDER="nosuch"/' $CFG/jobs/ct.cfg
check "a failure alerts"                          grep -q -- '-i alert -s NVR Footage Retention: ct failed' <<<"$(sent run ct)"
check "and is logged as an error"                 grep -q '\[ct\] error: ' /var/log/nvr-footage-retention.log
check "the same failure doesn't alert again"      test -z "$(sent run ct)"
sed -i 's/^FOLDER=.*/FOLDER="cams"/' $CFG/jobs/ct.cfg
check "recovery isn't notified with Errors only"  test -z "$(sent run ct)"
# Over a limit with only protected footage left: a warning, not an error.
sed -i 's/^KEEP_DAYS=.*//' $CFG/jobs/ct.cfg; echo 'KEEP_DAYS="365"' >> $CFG/jobs/ct.cfg
head -c 30000000 /dev/zero > $W/big.bin
check "over a limit sends nothing with Errors only" test -z "$(sent run ct)"
check "and is logged as a warning"                grep -q '\[ct\] warning: ' /var/log/nvr-footage-retention.log
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="warnings"/' $CFG/jobs/ct.cfg
echo 'LAST_RESULT="ok"' >> $CFG/state/ct.state
check "it warns with Errors and warnings"         grep -q -- '-i warning -s NVR Footage Retention: ct is over its limits' <<<"$(sent run ct)"
check "the warning isn't repeated"                test -z "$(sent run ct)"
rm -f $W/big.bin; sed -i 's/^KEEP_DAYS=.*/KEEP_DAYS="0"/' $CFG/jobs/ct.cfg
check "its recovery isn't notified either"        test -z "$(sent run ct)"
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="errors"/' $CFG/jobs/ct.cfg
check "a quiet check sends nothing"               test -z "$(sent run ct)"
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="all"/; s/^FOLDER=.*/FOLDER="nosuch"/' $CFG/jobs/ct.cfg
sent run ct >/dev/null
sed -i 's/^FOLDER=.*/FOLDER="cams"/' $CFG/jobs/ct.cfg
check "recovery is notified with every purge"     grep -q -- '-i normal -s NVR Footage Retention: ct is within its limits again' <<<"$(sent run ct)"
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="errors"/' $CFG/jobs/ct.cfg

echo "== log level"
: > /var/log/nvr-footage-retention.log
check "default level skips quiet checks"          bash -c '"$0" run ct >/dev/null; ! grep -q "within limits" /var/log/nvr-footage-retention.log' "$FR"
check "the page saves the log level"              grep -q '"ok":true' <<<"$(php_post '{"action":"save-settings","LOG_LEVEL":"all"}')"
check "and it's stored for all jobs"              grep -q '^LOG_LEVEL="all"' $CFG/nvr-footage-retention.cfg
check "Everything logs quiet checks"             bash -c '"$0" run ct >/dev/null; grep -q "\[ct\] within limits" /var/log/nvr-footage-retention.log' "$FR"
check "status returns the log level"              grep -q '"LOG_LEVEL":"all"' <<<"$(php_get '{"action":"status"}')"
check "an invalid log level is refused"           grep -q 'invalid log level' <<<"$(php_post '{"action":"save-settings","LOG_LEVEL":"loud"}')"
C=$CFG/nvr-footage-retention.cron
check "the log is cleared every 24 hours by default" grep -q "^0 0 \* \* \* .* clear-log " $C
check "the page sets every 6 hours"               bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-settings\",\"LOG_CLEAR_HOURS\":\"6\"}' | grep -q ok && grep -q '^0 \*/6 \* \* \* .* clear-log ' $C"
check "and every hour"                            bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-settings\",\"LOG_CLEAR_HOURS\":\"1\"}' | grep -q ok && grep -q '^0 \* \* \* \* .* clear-log ' $C"
check "other schedules are refused"               grep -q 'invalid log clearing' <<<"$(php_post '{"action":"save-settings","LOG_CLEAR_HOURS":"7"}')"
L=/var/log/nvr-footage-retention.log
{ echo "$(date -d '-6 days' '+%Y-%m-%d %H:%M:%S') [ct] old entry"; echo "an old entry's second line"
  echo "$(date -d '-4 days' '+%Y-%m-%d %H:%M:%S') [ct] recent entry"; echo "a recent entry's second line"; } > $L
check "clear-log removes entries over 5 days old by default" bash -c '"$0" clear-log && ! grep -q "old entry" '$L' && grep -q "recent entry" '$L "$FR"
check "lines without a time go with their entry"  bash -c "! grep -q \"old entry's second\" $L && grep -q \"recent entry's second\" $L"
check "the page sets the age"                     bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-settings\",\"LOG_CLEAR_DAYS\":\"1\"}' | grep -q ok && \"$FR\" clear-log && ! grep -q 'recent entry' $L"
check "other ages are refused"                    grep -q 'invalid age of log entries' <<<"$(php_post '{"action":"save-settings","LOG_CLEAR_DAYS":"7"}')"
php_post '{"action":"save-settings","LOG_CLEAR_DAYS":"0"}' >/dev/null
check "any age empties the log"                   bash -c 'echo "$(date "+%Y-%m-%d %H:%M:%S") x" >> '$L' && "$0" clear-log && test ! -s '$L "$FR"
php_post '{"action":"save-settings","LOG_CLEAR_DAYS":"5"}' >/dev/null
php_post '{"action":"save-settings","LOG_CLEAR_HOURS":"0"}' >/dev/null
check "never takes the line away"                 bash -c "! grep -q clear-log $C 2>/dev/null"
php_post '{"action":"save-settings","LOG_CLEAR_HOURS":"24"}' >/dev/null
check "the page saves the preview skip"           grep -q '"ok":true' <<<"$(php_post '{"action":"save-settings","PREVIEW_SKIP":"10"}')"
check "and status returns it"                     grep -q '"PREVIEW_SKIP":"10"' <<<"$(php_get '{"action":"status"}')"
check "a skip over 600 is refused"                grep -q 'invalid skip' <<<"$(php_post '{"action":"save-settings","PREVIEW_SKIP":"601"}')"
check "and one that isn't a number"               grep -q 'invalid skip' <<<"$(php_post '{"action":"save-settings","PREVIEW_SKIP":"5s"}')"
check "status says clips start playing by default" grep -q '"PREVIEW_AUTOPLAY":"1"' <<<"$(php_get '{"action":"status"}')"
check "the page turns that off"                   bash -c "$(declare -f php_post php_get); P=$P; php_post '{\"action\":\"save-settings\",\"PREVIEW_AUTOPLAY\":\"0\"}' | grep -q ok && php_get '{\"action\":\"status\"}' | grep -q '\"PREVIEW_AUTOPLAY\":\"0\"'"
check "and refuses anything but 0 or 1"           grep -q 'invalid PREVIEW_AUTOPLAY' <<<"$(php_post '{"action":"save-settings","PREVIEW_AUTOPLAY":"yes"}')"
check "the player opens muted by default"         grep -q '"PREVIEW_MUTE":"1"' <<<"$(php_get '{"action":"status"}')"
check "a bad mute value is refused"               grep -q 'invalid PREVIEW_MUTE' <<<"$(php_post '{"action":"save-settings","PREVIEW_MUTE":"2"}')"
check "Browse opens oldest first by default"      grep -q '"BROWSE_SORT":"oldest"' <<<"$(php_get '{"action":"status"}')"
check "the page sets newest first"                bash -c "$(declare -f php_post php_get); P=$P; php_post '{\"action\":\"save-settings\",\"BROWSE_SORT\":\"newest\"}' | grep -q ok && php_get '{\"action\":\"status\"}' | grep -q '\"BROWSE_SORT\":\"newest\"'"
check "and the mixed orders"                    bash -c "$(declare -f php_post php_get); P=$P; php_post '{\"action\":\"save-settings\",\"BROWSE_SORT\":\"oldest-newest\"}' | grep -q ok && php_get '{\"action\":\"status\"}' | grep -q '\"BROWSE_SORT\":\"oldest-newest\"'"
check "and refuses any other order"               grep -q 'invalid BROWSE_SORT' <<<"$(php_post '{"action":"save-settings","BROWSE_SORT":"name"}')"
check "the player keeps its default keys"         grep -q '"PREVIEW_KEYS":""' <<<"$(php_get '{"action":"status"}')"
check "the page saves changed keys"                bash -c "$(declare -f php_post php_get); P=$P; php_post '{\"action\":\"save-settings\",\"PREVIEW_KEYS\":\"next=j;less=%2C\"}' | grep -q ok && php_get '{\"action\":\"status\"}' | grep -q '\"PREVIEW_KEYS\":\"next=j;less=%2C\"'"
check "and refuses a malformed list"               grep -q 'invalid PREVIEW_KEYS' <<<"$(php_post '{"action":"save-settings","PREVIEW_KEYS":"next=\"j\""}')"
php_post '{"action":"save-settings","PREVIEW_KEYS":""}' >/dev/null

echo "== recording time formats"
check "status lists the built-in formats"          grep -q '"id":"unifi","label":"UniFi Protect"' <<<"$(php_get '{"action":"status"}')"
check "save-formats needs POST"                    grep -q 'POST required' <<<"$(php_get '{"action":"save-formats","FORMATS":"[]"}')"
check "the page saves a format of the user's"      grep -q '"ok":true' <<<"$(php_post '{"action":"save-formats","FORMATS":"[{\"name\":\"cams-eu\",\"format\":\"cam_{DD}.{MM}.{YYYY}-{hh}h{mm}m{ss}s\"}]"}')"
check "it is stored as name, tab, format"          grep -qP '^cams-eu\tcam_\{DD\}' $CFG/time-formats.list
check "and status lists it"                        grep -q '"id":"cams-eu","label":"cams-eu","format":"cam_{DD}.{MM}.{YYYY}-{hh}h{mm}m{ss}s","builtin":false' <<<"$(php_get '{"action":"status"}')"
check "a built-in name is refused"                 grep -q 'built-in format' <<<"$(php_post '{"action":"save-formats","FORMATS":"[{\"name\":\"unifi\",\"format\":\"{YYYY}{MM}{DD}\"}]"}')"
check "a format without a day is refused"          grep -q 'Format x:' <<<"$(php_post '{"action":"save-formats","FORMATS":"[{\"name\":\"x\",\"format\":\"{YYYY}-{MM}\"}]"}')"
check "two with one name are refused"              grep -q 'Two formats' <<<"$(php_post '{"action":"save-formats","FORMATS":"[{\"name\":\"a\",\"format\":\"{YYYY}{MM}{DD}\"},{\"name\":\"a\",\"format\":\"{YYYY}{M}{D}\"}]"}')"
sed -i 's/^TIME_FORMAT=.*//' $CFG/jobs/ct.cfg; echo 'TIME_FORMAT="cams-eu"' >> $CFG/jobs/ct.cfg
check "a job can use it"                           bash -c '"$0" check ct | grep -qx ok' "$FR"
check "a format a job uses can't be removed"       grep -q 'used by the job ct' <<<"$(php_post '{"action":"save-formats","FORMATS":"[]"}')"
check "a job naming no format is refused"          bash -c "sed -i 's/^TIME_FORMAT=.*/TIME_FORMAT=\"gone\"/' $CFG/jobs/ct.cfg; \"\$0\" check ct 2>&1 | grep -q \"time format 'gone' doesn't exist\"" "$FR"
# A job needing attention (here: its format gone) stays enabled but isn't run or scheduled; it notifies once when
# found, and each time the plugin loads; a disabled one doesn't.
sed -i '/^ENABLED=/d' $CFG/jobs/ct.cfg; echo 'ENABLED="yes"' >> $CFG/jobs/ct.cfg; rm -f $CFG/state/ct.state
LOST=$(sent run ct)
check "a job needing attention stays enabled"      grep -q '^ENABLED="yes"' $CFG/jobs/ct.cfg
check "and isn't run, but marked failed"           grep -q '^LAST_SUMMARY="settings: the time format' $CFG/state/ct.state
check "with an error notification"                 grep -q -- "-i alert .*ct needs attention.*time format 'gone' doesn't exist" <<<"$LOST"
check "only once while it stays the same"          bash -c '! grep -q "needs attention" <<<"$0"' "$(sent run ct)"
check "and isn't scheduled"                        bash -c "\"\$0\" apply-schedule >/dev/null; ! grep -q ' run ct ' $CFG/nvr-footage-retention.cron 2>/dev/null" "$FR"
check "it reminds each time the plugin loads"      grep -q -- "ct needs attention" <<<"$(sent startup)"
check "and again at the next load"                 grep -q -- "ct needs attention" <<<"$(sent startup)"
sed -i 's/^ENABLED=.*/ENABLED="no"/' $CFG/jobs/ct.cfg
check "a disabled one doesn't"                     bash -c '! grep -q "needs attention" <<<"$0"' "$(sent startup)"
check "it can be enabled again"                   grep -q '"ok":true' <<<"$(php_post '{"action":"set-enabled","JOB":"ct","ENABLED":"yes"}')"
check "but still isn't scheduled"                  bash -c "grep -q '^ENABLED=\"yes\"' $CFG/jobs/ct.cfg && ! grep -q ' run ct ' $CFG/nvr-footage-retention.cron 2>/dev/null"
sed -i 's/^TIME_FORMAT=.*//' $CFG/jobs/ct.cfg
check "once unused it can be removed"              bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-formats\",\"FORMATS\":\"[]\"}' | grep -q ok && test ! -e $CFG/time-formats.list"
mkdir -p /mnt/testpool/tf/2026-12-01 /mnt/testpool/tf/.thumbs; : > "/mnt/testpool/tf/cam_02.12.2026-20h22m57s.mp4"; : > /mnt/testpool/tf/other.mp4; : > /mnt/testpool/tf/2026-12-01/x.mp4
: > /mnt/testpool/tf/.DS_Store; : > /mnt/testpool/tf/.thumbs/a.jpg
TF=$(php_get '{"action":"test-format","PATH":"/mnt/testpool/tf","FORMAT":"cam_{DD}.{MM}.{YYYY}-{hh}h{mm}m{ss}s"}')
check "test-format fails when files aren't read"   grep -q "FAILED: the format can't read 2 of 3 file(s): 1 would use a date in their folders, 1 their modified time" <<<"$TF"
check "hidden files are ignored"                   grep -q '2 hidden file(s) ignored' <<<"$TF"
check "and shows the time it read"                 grep -q '2026-12-02 20:22:57  cam_02.12.2026' <<<"$TF"
check "and the files it didn't"                    grep -q 'modified time .*other.mp4' <<<"$TF"
check "it deletes nothing"                         test -e /mnt/testpool/tf/other.mp4 -a -e /mnt/testpool/tf/2026-12-01/x.mp4
check "test-format refuses a folder outside /mnt"  grep -q 'Choose a folder on a disk' <<<"$(php_get '{"action":"test-format","PATH":"/etc","FORMAT":""}')"
check "and a bad format"                           grep -q 'Invalid time format' <<<"$(php_get '{"action":"test-format","PATH":"/mnt/testpool/tf","FORMAT":"{YYYY}"}')"
check "and a folder that resolves elsewhere"       bash -c 'ln -sfn /etc /mnt/testpool/tf-link; "$0" test-format /mnt/testpool/tf-link "" 2>&1 | grep -q "not a folder on a disk"; r=$?; rm -f /mnt/testpool/tf-link; exit $r' "$FR"
rm -rf /mnt/testpool/tf/other.mp4 /mnt/testpool/tf/2026-12-01
check "and passes when it reads every file"        grep -q 'PASSED: the format reads the recording time of all 1 file(s)' <<<"$(php_get '{"action":"test-format","PATH":"/mnt/testpool/tf","FORMAT":"cam_{DD}.{MM}.{YYYY}-{hh}h{mm}m{ss}s"}')"
rm -f /mnt/testpool/tf/cam_*
check "a folder of only hidden files fails"        grep -q 'FAILED: no files to test in this folder (only hidden ones)' <<<"$(php_get '{"action":"test-format","PATH":"/mnt/testpool/tf","FORMAT":""}')"
rm -rf /mnt/testpool/tf
# The NVR built-ins read their own layouts (test-format takes the format itself, as the page sends it).
fmt_of() { php -r 'require "/usr/local/emhttp/plugins/nvr-footage-retention/include/common.php"; echo BUILTIN_FORMATS[$argv[1]][1];' "$1"; }
mkdir -p /mnt/testpool/tfr /mnt/testpool/tff/2026-12-02/20/front /mnt/testpool/tfd/SN123/2026-12-02/001/dav/20
: > /mnt/testpool/tfr/Driveway_00_20261202202257.mp4
: > /mnt/testpool/tff/2026-12-02/20/front/22.57.mp4
: > "/mnt/testpool/tfd/SN123/2026-12-02/001/dav/20/20.22.57-20.37.57[M][0@0][0].dav"
for nvr in reolink:tfr frigate:tff dahua:tfd; do
  F=$(fmt_of "${nvr%%:*}"); D=${nvr#*:}
  check "the ${nvr%%:*} format reads its files"   grep -q '2026-12-02 20:22:57' <<<"$("$FR" test-format /mnt/testpool/"$D" "$F")"
done
check "any built-in format reads 14 digits"       grep -q '2026-12-02 20:22:57' <<<"$("$FR" test-format /mnt/testpool/tfr "")"
php_post '{"action":"save-formats","FORMATS":"[{\"name\":\"zz-cam\",\"format\":\"{YYYY}{MM}{DD}\"},{\"name\":\"aa-cam\",\"format\":\"{YYYY}-{M}-{D}\"}]"}' >/dev/null
check "own formats come first, in the order saved" bash -c 'grep -q "\"formats\":\[{\"id\":\"zz-cam\".*{\"id\":\"aa-cam\".*{\"id\":\"iso\"" <<<"$0"' "$(php_get '{"action":"status"}')"
php_post '{"action":"save-formats","FORMATS":"[]"}' >/dev/null
check "status lists the NVR formats with examples" grep -q '"id":"frigate","label":"Frigate".*"example":"2026-12-02' <<<"$(php_get '{"action":"status"}')"
rm -rf /mnt/testpool/tfr /mnt/testpool/tff /mnt/testpool/tfd

echo "== names the time format can't read"
U=/mnt/testpool/un; mkdir -p $U/.thumbs; : > "$U/Cam 12-2-2026, 8.22.57pm PST.mp4"; : > $U/.thumbs/a.jpg; : > $U/notes.txt
printf 'DISK="testpool"\nFOLDER="un"\nMAX_AGE_DAYS="3650"\nMATCH="*.mp4;*.jpg"\nSCHEDULE="disabled"\nJOB_NOTIFY="none"\n' > $CFG/jobs/un.cfg
check "all read, hidden and other files aside: nothing sent" test -z "$(sent run un)"
check "and none counted"                           grep -q '^STAT_UNREAD="0"' $CFG/state/un.state
: > $U/clip-17.mp4; : > $U/clip-18.mp4
UN=$(sent run un)
check "unreadable names alert by default"          grep -q -- "-i alert -s NVR Footage Retention: un has names it can't read" <<<"$UN"
check "whatever JOB_NOTIFY says, with the count"   grep -q '2 file(s) have names the time format unifi' <<<"$UN"
check "and examples"                               grep -q "for example: clip-1[78].mp4; clip-1[78].mp4" <<<"$UN"
check "logged as an error"                         grep -q "\[un\] error: 2 file(s) have names" /var/log/nvr-footage-retention.log
check "the card's count is saved"                  grep -q '^STAT_UNREAD="2"' $CFG/state/un.state
check "the job still ran"                          grep -q '^LAST_RESULT="ok"' $CFG/state/un.state
check "sent once, not at every check"              test -z "$(sent run un)"
rm -f $U/clip-*; "$FR" run un >/dev/null 2>&1
echo 'UNREAD_NOTIFY="info"' >> $CFG/jobs/un.cfg; : > $U/clip-19.mp4
check "or as information"                          grep -q -- "-i normal -s NVR Footage Retention: un has names" <<<"$(sent run un)"
rm -f $U/clip-*; "$FR" run un >/dev/null 2>&1; sed -i 's/^UNREAD_NOTIFY=.*/UNREAD_NOTIFY="none"/' $CFG/jobs/un.cfg; : > $U/clip-20.mp4
check "or not at all"                              test -z "$(sent run un)"
check "an unknown setting is refused"              grep -qi 'invalid unreadable-names' <<<"$(php_post '{"action":"save-job","JOB":"un","UNREAD_NOTIFY":"loud"}')"
check "the script refuses it too"                  bash -c "sed -i 's/^UNREAD_NOTIFY=.*/UNREAD_NOTIFY=\"loud\"/' $CFG/jobs/un.cfg; \"\$0\" check un 2>&1 | grep -q 'invalid unreadable-names'" "$FR"
rm -f $CFG/jobs/un.cfg $CFG/state/un.state; rm -rf $U
printf 'LOG_LEVEL="errors"\n' > $CFG/nvr-footage-retention.cfg
: > /var/log/nvr-footage-retention.log
sed -i 's/^FOLDER=.*/FOLDER="nosuch"/' $CFG/jobs/ct.cfg
"$FR" run ct >/dev/null 2>&1
sed -i 's/^FOLDER=.*/FOLDER="cams"/' $CFG/jobs/ct.cfg
check "Errors still logs errors"                  grep -q '\[ct\] error: ' /var/log/nvr-footage-retention.log
printf 'LOG_LEVEL="$(touch /tmp/pwned-log)"\n' > $CFG/nvr-footage-retention.cfg
"$FR" run ct >/dev/null 2>&1
check "the global settings are read as data"      test ! -e /tmp/pwned-log
rm -f $CFG/nvr-footage-retention.cfg

echo "== which kinds a job sends"
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="recovery"/; s/^FOLDER=.*/FOLDER="nosuch"/' $CFG/jobs/ct.cfg
check "an unticked kind isn't sent"               test -z "$(sent run ct)"
sed -i 's/^FOLDER=.*/FOLDER="cams"/' $CFG/jobs/ct.cfg
check "a ticked kind is"                          grep -q 'within its limits again' <<<"$(sent run ct)"
check "the page stores the ticked kinds"          grep -q '"ok":true' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"nk","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9","JOB_NOTIFY":"error,purge"}')"
check "as a list"                                 grep -q '^JOB_NOTIFY="error,purge"' $CFG/jobs/nk.cfg
check "and refuses unknown kinds"                 grep -qi 'invalid notification' <<<"$(php_post '{"action":"save-job","JOB":"nk","JOB_NOTIFY":"error,loud"}')"
php_post '{"action":"delete-job","JOB":"nk"}' >/dev/null
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="errors"/' $CFG/jobs/ct.cfg

echo "== notification delivery"
check "Unraid's settings by default (no override)" grep -q -- '-i alert -s NVR Footage Retention: test (error)' <<<"$(sent notify-test error)"
check "the page saves custom delivery"            grep -q '"ok":true' <<<"$(php_post '{"action":"save-settings","NOTIFY_ROUTE":"custom","NOTIFY_ERROR":"5","NOTIFY_WARNING":"0","NOTIFY_INFO":"1"}')"
check "no email address is stored"               bash -c '! grep -q NOTIFY_EMAIL '"$CFG"'/nvr-footage-retention.cfg'
check "errors go to the chosen channels"          grep -q -- '-i alert 5 -s NVR Footage Retention: test (error)' <<<"$(sent notify-test error)"
check "email goes to Unraid's recipients"        bash -c '! grep -q -- " -r " /tmp/notify.log'
check "a kind set to nowhere is not sent"         test -z "$(sent notify-test warning)"
check "and its test says so"                      bash -c '"$0" notify-test warning 2>&1 | grep -q nowhere' "$FR"
check "job alerts use the routing too"            bash -c 'sed -i "s/^FOLDER=.*/FOLDER=\"nosuch\"/" '"$CFG"'/jobs/ct.cfg; echo LAST_RESULT=\"ok\" >> '"$CFG"'/state/ct.state; : > /tmp/notify.log; "$0" run ct; sleep 0.5; sed -i "s/^FOLDER=.*/FOLDER=\"cams\"/" '"$CFG"'/jobs/ct.cfg; grep -q -- "-i alert 5 -s NVR Footage Retention: ct failed" /tmp/notify.log' "$FR"
check "a bad channel value is refused"            grep -q 'invalid NOTIFY_INFO' <<<"$(php_post '{"action":"save-settings","NOTIFY_INFO":"9"}')"
check "the page can send a test"                  grep -q '"ok":true' <<<"$(php_post '{"action":"notify-test","KIND":"purge"}')"
php_post '{"action":"save-settings","NOTIFY_RECOVER":"6","NOTIFY_INFO":"1"}' >/dev/null
check "recoveries have their own channels"        grep -q -- '-i normal 6 -s NVR Footage Retention: test (recovery)' <<<"$(sent notify-test recovery)"
check "separate from purges"                      grep -q -- '-i normal 1 -s NVR Footage Retention: test (purge)' <<<"$(sent notify-test purge)"
check "status describes Unraid's setup"           grep -q '"unraid_notify":{' <<<"$(php_get '{"action":"status"}')"
printf 'NOTIFY_ROUTE="custom"\nNOTIFY_EMAIL="$(touch /tmp/pwned-n)"\nNOTIFY_ERROR="7;touch /tmp/pwned-m"\n' > $CFG/nvr-footage-retention.cfg
"$FR" notify-test error >/dev/null 2>&1; sleep 0.5
check "delivery settings are read as data"        test ! -e /tmp/pwned-n -a ! -e /tmp/pwned-m
check "and bad values fall back to defaults"      grep -q -- '-i alert 7 -s' /tmp/notify.log
rm -f $CFG/nvr-footage-retention.cfg
"$FR" run ct >/dev/null 2>&1

echo "== crashes"
R=/var/run/nvr-footage-retention
: > /var/log/nvr-footage-retention.log
sed -i 's/^JOB_NOTIFY=.*/JOB_NOTIFY="errors"/' $CFG/jobs/ct.cfg
"$FR" run ct >/dev/null 2>&1
# The state folder replaced by a file: the check fails part-way, where nothing expects it to.
mv $CFG/state $CFG/state.bak; touch $CFG/state
out=$(sent run ct)
rm -f $CFG/state; mv $CFG/state.bak $CFG/state
check "a check that dies part-way alerts"         grep -q -- '-i alert -s NVR Footage Retention: ct failed' <<<"$out"
check "and is logged as an error"                 grep -q '\[ct\] error: the check stopped unexpectedly' /var/log/nvr-footage-retention.log
check "and leaves no marker behind"               test ! -e $R/ct.running
check "the lock is free afterwards"               flock -n $R/ct.lock true
echo $(( $(date +%s) - 600 )) > $R/ct.running
"$FR" run ct >/dev/null 2>&1
check "a killed check is reported by the next"    grep -q 'previous check (started .*) was killed' /var/log/nvr-footage-retention.log
check "which then runs normally"                  grep -q '^LAST_RESULT="ok"' $CFG/state/ct.state
# A check holding the lock for hours: reported once, then quietly skipped.
flock $R/ct.lock sleep 4 & holder=$!; sleep 0.5
echo $(( $(date +%s) - 3 * 3600 )) > $R/ct.running
check "a stuck check alerts"                      grep -q -- "-i alert -s NVR Footage Retention: ct's check is stuck" <<<"$(sent run ct)"
check "only once"                                 test -z "$(sent run ct)"
check "and is logged as an error"                 grep -q '\[ct\] error: the check started .* may be stuck' /var/log/nvr-footage-retention.log
wait $holder 2>/dev/null; rm -f $R/ct.running   # the lock is held by sleep, so let it end
"$FR" run ct >/dev/null 2>&1
check "the stuck report clears once it ends"      test ! -e $R/ct.stuck
# SIGTERM part-way through
for i in $(seq 1 3000); do : > "$W/t-$i.mp4"; done
"$FR" run ct >/dev/null 2>&1 & pid=$!; sleep 0.15; kill -TERM $pid 2>/dev/null; wait $pid 2>/dev/null
rm -f $W/t-*.mp4
check "a stopped check is recorded"               bash -c 'grep -q "stopped (SIGTERM)" /var/log/nvr-footage-retention.log || grep -q "^LAST_RESULT=\"ok\"" '"$CFG/state/ct.state"
"$FR" run ct >/dev/null 2>&1

echo "== array stopped"
printf 'mdState="STOPPED"\n' > /tmp/var.ini
export FOOTAGE_RETENTION_VAR_INI=/tmp/var.ini
: > /var/log/nvr-footage-retention.log
before=$(grep LAST_RUN $CFG/state/ct.state)
check "run skips while the array is stopped"      grep -q "array isn't started" <<<"$("$FR" run ct)"
check "a skip sends no notification"              test -z "$(sent run ct)"
check "the skip is logged once"                   test "$(grep -c 'checks paused' /var/log/nvr-footage-retention.log)" = 1
check "a skip doesn't touch the job's state"      test "$before" = "$(grep LAST_RUN $CFG/state/ct.state)"
check "preview refuses while stopped"             bash -c '! "$0" preview ct' "$FR"
check "the page backend reports the array"        grep -q '"array":false' <<<"$(php_get '{"action":"status"}')"
printf 'mdState="STARTED"\n' > /tmp/var.ini
check "runs again once started"                   bash -c '! "$0" run ct | grep -q skipped' "$FR"
check "the page backend reports it started"       grep -q '"array":true' <<<"$(php_get '{"action":"status"}')"
unset FOOTAGE_RETENTION_VAR_INI

echo "== waiting for the folder after the array starts"
export FOOTAGE_RETENTION_WAIT_STEP=1
check "array-starting notes the time"              bash -c '"$0" array-starting && [ $(( $(date +%s) - $(cat /var/run/nvr-footage-retention/array-started) )) -le 5 ]' "$FR"
check "the page sets the wait"                     bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-settings\",\"START_WAIT\":\"1\"}' | grep -q ok && grep -qx 'START_WAIT=\"1\"' $CFG/nvr-footage-retention.cfg"
check "and refuses more than 120 minutes"          grep -q 'invalid wait' <<<"$(php_post '{"action":"save-settings","START_WAIT":"121"}')"
mkdir -p $W/later
php_post '{"action":"save-job","NEW":"1","JOB":"sw","NAME":"SW","DISK":"testpool","FOLDER":"cams/later","MAX_AGE_DAYS":"9"}' >/dev/null
rmdir $W/later
echo $(( $(date +%s) - 50 )) > /var/run/nvr-footage-retention/array-started
out=$( (sleep 2; mkdir -p $W/later) & "$FR" run sw 2>&1)
check "a check soon after the start waits for its folder" grep -q 'waiting: folder .* does not exist' <<<"$out"
check "and runs once it is there"                  grep -qx 'LAST_RESULT="ok"' $CFG/state/sw.state
rmdir $W/later; echo $(( $(date +%s) - 58 )) > /var/run/nvr-footage-retention/array-started
out=$("$FR" run sw 2>&1 || true)
check "still missing when the wait is up, it fails" grep -qx 'LAST_RESULT="failed"' $CFG/state/sw.state
check "and says it waited"                         grep -q 'after waiting 1 minute(s)' <<<"$out"
rm -f $CFG/state/sw.state; echo $(( $(date +%s) - 120 )) > /var/run/nvr-footage-retention/array-started
out=$("$FR" run sw 2>&1 || true)
check "later on, it fails without waiting"         bash -c '! grep -q waiting <<<"$0" && grep -q "does not exist" <<<"$0"' "$out"
php_post '{"action":"delete-job","JOB":"sw"}' >/dev/null; rm -f $CFG/state/sw.state /var/run/nvr-footage-retention/array-started
php_post '{"action":"save-settings","START_WAIT":"10"}' >/dev/null
unset FOOTAGE_RETENTION_WAIT_STEP

echo "== config files are read as data, never run"
cat > $CFG/jobs/ct.cfg <<'EOF'
DISK="testpool"
FOLDER="$(touch /tmp/pwned-1)"
SCHEDULE="*/5 * * * *;$(touch /tmp/pwned-2)"
MATCH=`touch /tmp/pwned-3`
touch /tmp/pwned-4
EOF
"$FR" check ct >/dev/null 2>&1; "$FR" status ct >/dev/null 2>&1; "$FR" apply-schedule >/dev/null 2>&1; "$FR" run ct >/dev/null 2>&1
php_get '{"action":"status"}' >/dev/null 2>&1
check "nothing in a job file was executed"         bash -c '! ls /tmp/pwned-* 2>/dev/null | grep -q .'
check "a broken job file is left out of cron"      bash -c "! grep -q ' ct ' $CFG/nvr-footage-retention.cron 2>/dev/null"
rm -f $CFG/jobs/ct.cfg $CFG/state/ct.state

echo "== web backend"
check "status is JSON with the jobs"               bash -c "php_get() { $(declare -f php_get | tail -n +2); }; P=$P; php_get '{\"action\":\"status\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); exit(is_array(\$j[\"jobs\"] ?? null)?0:1);'"
check "a job without limits is refused"            grep -q 'at least one limit' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"web","DISK":"testpool","FOLDER":"cams"}')"
check "a bad disk name is refused"                 grep -qi 'invalid disk' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"web","DISK":"../etc","FOLDER":"cams","MAX_AGE_DAYS":"9"}')"
check "a folder with .. is refused"                grep -qi 'invalid folder' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"web","DISK":"testpool","FOLDER":"cams/../..","MAX_AGE_DAYS":"9"}')"
check "a valid job is saved"                       grep -q '"ok":true' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"web","DISK":"testpool","FOLDER":"/cams/","MAX_AGE_DAYS":"9","MATCH_LINES":"*.mp4\n*.jpg"}')"
check "patterns stored with ; and folder trimmed"  bash -c "grep -q '^MATCH=\"\*.mp4;\*.jpg\"' $CFG/jobs/web.cfg && grep -q '^FOLDER=\"cams\"' $CFG/jobs/web.cfg"
check "the script accepts what the page saved"     "$FR" check web
check "saving schedules it"                        grep -q ' run web ' $CFG/nvr-footage-retention.cron
check "a duplicate name is refused"                grep -q 'already exists' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"web","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}')"
php_post '{"action":"start","JOB":"web","MODE":"preview"}' >/dev/null; sleep 2
check "preview started from the page has output"   grep -q 'Preview - nothing is deleted' /var/run/nvr-footage-retention/web.out
check "Disable turns it off"                       bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"set-enabled\",\"JOB\":\"web\",\"ENABLED\":\"no\"}' | grep -q ok && grep -q '^ENABLED=\"no\"' $CFG/jobs/web.cfg"
check "and takes it off the schedule"              bash -c "! grep -q ' run web ' $CFG/nvr-footage-retention.cron 2>/dev/null"
check "and Run is refused"                         grep -q 'web is disabled' <<<"$(php_post '{"action":"start","JOB":"web","MODE":"run"}')"
check "with its other settings kept"               grep -q '^MATCH="\*.mp4;\*.jpg"' $CFG/jobs/web.cfg
check "Enable puts it back on the schedule"        bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"set-enabled\",\"JOB\":\"web\",\"ENABLED\":\"yes\"}' | grep -q ok && grep -q ' run web ' $CFG/nvr-footage-retention.cron"
check "delete-job removes it"                      bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"delete-job\",\"JOB\":\"web\"}' | grep -q ok && test ! -e $CFG/jobs/web.cfg"
echo "== job names and IDs"
check "a new job's ID is made from its name"       grep -q '"job":"front-cameras"' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"","NAME":"Front Cameras!","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}')"
check "the name is stored as typed"                grep -qx 'NAME="Front Cameras!"' $CFG/jobs/front-cameras.cfg
check "a second job with that name is refused"     grep -q 'already named' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"","NAME":"front cameras!","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}')"
check "a name like another's ID gets its own ID"   grep -q '"job":"front-cameras-2"' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"","NAME":"Front cameras","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}')"
check "renaming keeps the ID and its files"        bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-job\",\"NEW\":\"0\",\"JOB\":\"front-cameras\",\"NAME\":\"Driveway\"}' | grep -q ok && grep -qx 'NAME=\"Driveway\"' $CFG/jobs/front-cameras.cfg"
check "a name with a quote is refused"             grep -qi 'invalid name' <<<"$(php_post '{"action":"save-job","NEW":"0","JOB":"front-cameras","NAME":"a\"b"}')"
check "a new job needs a name or an ID"            grep -q 'Enter a name' <<<"$(php_post '{"action":"save-job","NEW":"1","JOB":"","NAME":"","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}')"
check "the script shows the name"                  grep -q 'Job:         Driveway (ID front-cameras)' <<<"$("$FR" status front-cameras)"
check "and the script refuses a bad name too"      bash -c "sed -i 's/^NAME=.*/NAME=\" lead\"/' $CFG/jobs/front-cameras.cfg; ! \"$FR\" check front-cameras 2>/dev/null"
php_post '{"action":"delete-job","JOB":"front-cameras"}' >/dev/null; php_post '{"action":"delete-job","JOB":"front-cameras-2"}' >/dev/null
echo "== job order"
lastjob() { php_get '{"action":"status"}' | php -r '$j=json_decode(stream_get_contents(STDIN),true)["jobs"]; echo end($j)["name"];'; }
# shellcheck disable=SC2329  # used inside bash -c below
firstjob() { php_get '{"action":"status"}' | php -r 'echo json_decode(stream_get_contents(STDIN),true)["jobs"][0]["name"];'; }
php_post '{"action":"save-job","NEW":"1","JOB":"aaa","NAME":"AAA","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}' >/dev/null
check "a new job goes to the bottom"                test "$(lastjob)" = aaa
check "the saved order puts it first"              bash -c "$(declare -f php_post php_get firstjob); P=$P; php_post '{\"action\":\"save-settings\",\"JOB_ORDER\":\"aaa\"}' | grep -q ok && test \"\$(firstjob)\" = aaa"
check "a bad order is refused"                      grep -q 'invalid JOB_ORDER' <<<"$(php_post '{"action":"save-settings","JOB_ORDER":"a,,b"}')"
php_post '{"action":"delete-job","JOB":"aaa"}' >/dev/null
check "deleting a job takes it out of the order"   bash -c "! grep -q 'JOB_ORDER=\"[^\"]*aaa' $CFG/nvr-footage-retention.cfg"
echo "== empty folders"
mkdir -p $W/ef/old $W/ef/new; touch -d '3 hours ago' $W/ef/old
php_post '{"action":"save-job","NEW":"1","JOB":"ef","NAME":"EF","DISK":"testpool","FOLDER":"cams/ef","MAX_AGE_DAYS":"9","EMPTY_HOURS":"2","SCHEDULE":"disabled"}' >/dev/null
"$FR" run ef >/dev/null 2>&1 || true
check "a folder empty longer than the hours goes"   test ! -e $W/ef/old
check "a newer one stays"                           test -d $W/ef/new
php_post '{"action":"save-job","JOB":"ef","NAME":"EF","DISK":"testpool","FOLDER":"cams/ef","MAX_AGE_DAYS":"9","EMPTY_HOURS":"0","SCHEDULE":"disabled"}' >/dev/null
sleep 1; "$FR" run ef >/dev/null 2>&1 || true
check "0 hours removes it at the next check"        test ! -e $W/ef/new
check "the watched folder itself stays"             test -d $W/ef
check "a bad value is refused"                      grep -qi 'invalid' <<<"$(php_post '{"action":"save-job","JOB":"ef","NAME":"EF","DISK":"testpool","FOLDER":"cams/ef","EMPTY_HOURS":"x"}')"
php_post '{"action":"delete-job","JOB":"ef"}' >/dev/null

echo "== global schedule"
mkdir -p $W/gl
php_post '{"action":"save-job","NEW":"1","JOB":"ga","NAME":"GA","DISK":"testpool","FOLDER":"cams/gl","MAX_AGE_DAYS":"9","SCHEDULE":"global","JOB_NOTIFY":"global"}' >/dev/null
php_post '{"action":"save-job","NEW":"1","JOB":"gb","NAME":"GB","DISK":"testpool","FOLDER":"cams/gl","MAX_AGE_DAYS":"9","SCHEDULE":"global","JOB_NOTIFY":"global"}' >/dev/null
sed -i 's/^FOLDER=.*/FOLDER="cams\/missing"/' $CFG/jobs/gb.cfg   # gb's folder is gone: its runs fail
"$FR" apply-schedule >/dev/null
check "one cron line runs the global jobs"         bash -c "test \$(grep -c ' run-global ' $CFG/nvr-footage-retention.cron) = 1"
check "and they get no line of their own"          bash -c "! grep -qE ' run g[ab] ' $CFG/nvr-footage-retention.cron"
check "a failing job doesn't stop the round"       grep -q 'ran 2 job(s), not ok: gb' <<<"$("$FR" run-global)"
check "so the other one ran"                       grep -qx 'LAST_RESULT="ok"' $CFG/state/ga.state
check "and the failing one is recorded"            grep -qx 'LAST_RESULT="failed"' $CFG/state/gb.state
check "the page sets the global schedule"          bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"save-settings\",\"GLOBAL_SCHEDULE\":\"0 4 * * *\"}' | grep -q ok && grep -q '^0 4 \* \* \* .* run-global' $CFG/nvr-footage-retention.cron"
check "and refuses global as the global schedule" grep -qi 'invalid global schedule' <<<"$(php_post '{"action":"save-settings","GLOBAL_SCHEDULE":"global"}')"
php_post '{"action":"save-settings","GLOBAL_NOTIFY":"error"}' >/dev/null; rm -f $CFG/state/gb.state
check "a job on global notifications sends what it says" grep -q 'GB failed' <<<"$(sent run gb)"
php_post '{"action":"save-settings","GLOBAL_NOTIFY":"none"}' >/dev/null; rm -f $CFG/state/gb.state
check "and nothing when it says none"              test -z "$(sent run gb)"
php_post '{"action":"save-settings","GLOBAL_SCHEDULE":"disabled"}' >/dev/null
check "a global schedule of never schedules nothing" bash -c "! grep -q run-global $CFG/nvr-footage-retention.cron 2>/dev/null"
php_post '{"action":"delete-job","JOB":"ga"}' >/dev/null; php_post '{"action":"delete-job","JOB":"gb"}' >/dev/null
php_post '{"action":"save-settings","GLOBAL_SCHEDULE":"*/15 * * * *","GLOBAL_NOTIFY":"error,warning"}' >/dev/null
mkdir -p $W/day1 $W/day2; head -c 3000000 /dev/zero > "$W/day1/a b, c.mp4"; head -c 1000000 /dev/zero > $W/day2/x.mp4; echo n > $W/top.txt
head -c 1000 /dev/zero > $W/day1/old.mp4; touch -d '-1 hour' $W/day1/old.mp4   # day1's older recording
php_post '{"action":"save-job","NEW":"1","JOB":"web","DISK":"testpool","FOLDER":"cams","MAX_AGE_DAYS":"9"}' >/dev/null
check "tree before any scan asks for one"          grep -q needs_scan <<<"$(rm -f /var/run/nvr-footage-retention/web.scan; php_get '{"action":"tree","JOB":"web","PATH":""}')"
check "scan from the page works"                   grep -q '"ok":true' <<<"$(php_post '{"action":"scan","JOB":"web"}')"
check "tree lists folders with their sizes"        bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"tree\",\"JOB\":\"web\",\"PATH\":\"\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); \$d=array_column(\$j[\"dirs\"],null,\"name\"); exit(\$d[\"day1\"][\"bytes\"]>=3000000 && \$d[\"day1\"][\"files\"]==2 && in_array(\"top.txt\",array_column(\$j[\"files\"],\"name\"))?0:1);'"
check "tree lists newest first when asked"         bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"tree\",\"JOB\":\"web\",\"PATH\":\"\",\"SORT\":\"newest\"}' | grep -q '\"dirs\":\[{\"name\":\"day2\"'"
check "oldest folders, newest inside: the top"    bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"tree\",\"JOB\":\"web\",\"PATH\":\"\",\"SORT\":\"oldest-newest\"}' | grep -q '\"dirs\":\[{\"name\":\"day1\"'"
check "and inside a folder"                        bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"tree\",\"JOB\":\"web\",\"PATH\":\"day1\",\"SORT\":\"oldest-newest\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); exit(array_column(\$j[\"files\"],\"name\")===[\"a b, c.mp4\",\"old.mp4\"]?0:1);'"
check "newest folders, oldest inside: the top"    bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"tree\",\"JOB\":\"web\",\"PATH\":\"\",\"SORT\":\"newest-oldest\"}' | grep -q '\"dirs\":\[{\"name\":\"day2\"'"
check "and inside a folder"                        bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"tree\",\"JOB\":\"web\",\"PATH\":\"day1\",\"SORT\":\"newest-oldest\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); exit(array_column(\$j[\"files\"],\"name\")===[\"old.mp4\",\"a b, c.mp4\"]?0:1);'"
check "tree opens a sub-folder"                    grep -q '"name":"a b, c.mp4"' <<<"$(php_get '{"action":"tree","JOB":"web","PATH":"day1"}')"
check "tree refuses .."                            grep -q 'invalid path' <<<"$(php_get '{"action":"tree","JOB":"web","PATH":"../x"}')"
check "clips lists every video in the folder"     bash -c "$(declare -f php_get); P=$P; o=\$(php_get '{\"action\":\"clips\",\"JOB\":\"web\",\"PATH\":\"\"}'); grep -q 'a b, c.mp4' <<<\"\$o\" && grep -q 'x.mp4' <<<\"\$o\" && ! grep -q top.txt <<<\"\$o\""
check "newest first when asked"                    bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"clips\",\"JOB\":\"web\",\"PATH\":\"\",\"SORT\":\"newest\"}' | grep -q '\"clips\":\[{\"path\":\"day2\\\\/x.mp4\"'"
check "a folder preview in a mixed order"         bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"clips\",\"JOB\":\"web\",\"PATH\":\"\",\"SORT\":\"oldest-newest\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); exit(array_slice(array_column(\$j[\"clips\"],\"path\"),0,3)===[\"day1/a b, c.mp4\",\"day1/old.mp4\",\"day2/x.mp4\"]?0:1);'"
check "and the other one"                          bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"clips\",\"JOB\":\"web\",\"PATH\":\"\",\"SORT\":\"newest-oldest\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); exit(array_slice(array_column(\$j[\"clips\"],\"path\"),0,3)===[\"day2/x.mp4\",\"day1/old.mp4\",\"day1/a b, c.mp4\"]?0:1);'"
check "only those under the folder asked for"      bash -c "$(declare -f php_get); P=$P; php_get '{\"action\":\"clips\",\"JOB\":\"web\",\"PATH\":\"day2\"}' | php -r '\$j=json_decode(stream_get_contents(STDIN),true); exit(array_column(\$j[\"clips\"],\"path\")===[\"day2/x.mp4\"]?0:1);'"
check "clips refuses .."                           grep -q 'invalid path' <<<"$(php_get '{"action":"clips","JOB":"web","PATH":"../x"}')"
check "delete-items refuses .."                    grep -q 'invalid path' <<<"$(php_post '{"action":"delete-items","JOB":"web","PATHS":"[\"../etc\"]"}')"
check "delete-items deletes the selection"         bash -c "$(declare -f php_post); P=$P; php_post '{\"action\":\"delete-items\",\"JOB\":\"web\",\"PATHS\":\"[\\\"day1\\\",\\\"top.txt\\\"]\"}' | grep -q ok && test ! -e $W/day1 && test ! -e $W/top.txt && test -e $W/day2/x.mp4"
check "delete-items needs POST"                    grep -q 'POST required' <<<"$(php_get '{"action":"delete-items","JOB":"web","PATHS":"[\"day2\"]"}')"
echo "== kept items (web backend)"
check "keep-items needs POST"                      grep -q 'POST required' <<<"$(php_get '{"action":"keep-items","JOB":"web","OP":"add","PATHS":"[\"day2\"]"}')"
check "keep-items refuses an unknown operation"    grep -q 'invalid operation' <<<"$(php_post '{"action":"keep-items","JOB":"web","OP":"lock","PATHS":"[\"day2\"]"}')"
check "keep-items refuses .."                      grep -q 'invalid path' <<<"$(php_post '{"action":"keep-items","JOB":"web","OP":"add","PATHS":"[\"../etc\"]"}')"
check "keep-items keeps a folder"                  grep -q '"ok":true' <<<"$(php_post '{"action":"keep-items","JOB":"web","OP":"add","PATHS":"[\"day2\"]"}')"
check "it is stored in the job's keep list"        grep -qx 'day2' $CFG/keep/web.list
check "tree marks the kept folder"                 grep -q '"name":"day2"[^}]*"kept":true' <<<"$(php_get '{"action":"tree","JOB":"web","PATH":""}')"
check "and what is inside it"                      grep -q '"name":"x.mp4"[^}]*"kept":true' <<<"$(php_get '{"action":"tree","JOB":"web","PATH":"day2"}')"
check "tree lists the kept items with their size"  grep -q '"keep":\[{"path":"day2","bytes":[1-9][0-9]*,"files":1,"exists":true}' <<<"$(php_get '{"action":"tree","JOB":"web","PATH":""}')"
check "status counts them"                         grep -q '"kept":1' <<<"$(php_get '{"action":"status"}')"
check "delete-items skips a kept folder"           grep -q 'skipped (kept): day2' <<<"$(php_post '{"action":"delete-items","JOB":"web","PATHS":"[\"day2\"]"}')"
check "so it is still there"                       test -e $W/day2/x.mp4
check "keep-items stops keeping it"                grep -q 'no longer kept: day2' <<<"$(php_post '{"action":"keep-items","JOB":"web","OP":"remove","PATHS":"[\"day2\"]"}')"
check "and the empty list is removed"              test ! -e $CFG/keep/web.list
check "keep changes aren't logged by default"      bash -c '! grep -q "\[web\] \(kept from purges\|no longer kept\)" /var/log/nvr-footage-retention.log'
printf 'LOG_LEVEL="all"\n' > $CFG/nvr-footage-retention.cfg
php_post '{"action":"keep-items","JOB":"web","OP":"add","PATHS":"[\"day2\"]"}' >/dev/null
php_post '{"action":"keep-items","JOB":"web","OP":"remove","PATHS":"[\"day2\"]"}' >/dev/null
check "Everything logs them"                       grep -q '\[web\] kept from purges: 1' /var/log/nvr-footage-retention.log
check "and stopping"                               grep -q '\[web\] no longer kept: 1' /var/log/nvr-footage-retention.log
rm -f $CFG/nvr-footage-retention.cfg
printf 'day2\n$(touch /tmp/pwned-k)\n../../etc\n' > $CFG/keep/web.list
"$FR" run web >/dev/null 2>&1; php_get '{"action":"tree","JOB":"web","PATH":""}' >/dev/null
check "the keep list is read as data"              test ! -e /tmp/pwned-k
check "and only valid paths in it count"           grep -q '"kept":2' <<<"$(php_get '{"action":"status"}')"   # day2 and the odd but valid name
echo "== preview media"
media() {  # query [range]: runs media.php, leaving the status in /tmp/media.status and the body in /tmp/media.body
  (cd $P/include && php -r '$_SERVER["REQUEST_METHOD"]="GET"; if ($argv[2] !== "") $_SERVER["HTTP_RANGE"]=$argv[2]; parse_str($argv[1], $_GET);
    register_shutdown_function(function(){ file_put_contents("/tmp/media.status", http_response_code() ?: 200); });
    include "media.php";' "$1" "${2:-}" > /tmp/media.body 2>/dev/null)
}
st() { cat /tmp/media.status; }
body() { cat /tmp/media.body; }
printf '0123456789' > $W/day2/clip.mp4; ln -sf /etc/hostname $W/day2/link.mp4; echo t > $W/day2/notes.txt
media 'JOB=web&PATH=day2/clip.mp4';                 check "a clip is served whole"           test "$(st) $(body)" = "200 0123456789"
media 'JOB=web&PATH=day2/clip.mp4' 'bytes=2-5';     check "a byte range is served (206)"     test "$(st) $(body)" = "206 2345"
media 'JOB=web&PATH=day2/clip.mp4' 'bytes=7-';      check "an open range runs to the end"    test "$(st) $(body)" = "206 789"
media 'JOB=web&PATH=day2/clip.mp4' 'bytes=-3';      check "a suffix range is served"         test "$(st) $(body)" = "206 789"
media 'JOB=web&PATH=day2/clip.mp4' 'bytes=50-60';   check "a bad range is refused (416)"     test "$(st)" = 416
media 'JOB=web&PATH=day2/link.mp4';                 check "a link is not served"             test "$(st)" = 403
media 'JOB=web&PATH=../../../etc/hostname';         check "a path with .. is not served"     test "$(st)" = 400
media 'JOB=web&PATH=day2/notes.txt';                check "a non-video file is not served"   test "$(st)" = 415
media 'JOB=nosuch&PATH=day2/clip.mp4';              check "an unknown job is refused"        test "$(st)" = 404
php_post '{"action":"delete-job","JOB":"web"}' >/dev/null
check "delete-job removes the keep list"           test ! -e $CFG/keep/web.list
check "a GET can't change anything"                grep -q 'POST required' <<<"$(php_get '{"action":"clear-log"}')"

echo "== moving the settings of the old name (footage-retention)"
M=/tmp/migrate-root; rm -rf $M; O=$M/boot/config/plugins/footage-retention
mkdir -p $O/jobs $O/state $O/keep $M/var/log/packages $M/var/log/plugins $M/usr/local/sbin $M/usr/local/emhttp/plugins/footage-retention $M/var/run/footage-retention
printf 'DISK="x"\n' > $O/jobs/cams.cfg; printf 'DISK="y"\n' > $O/jobs/yard.cfg; printf 'LAST_RESULT="ok"\n' > $O/state/cams.state
printf 'day2\n' > $O/keep/cams.list; printf 'LOG_LEVEL="all"\n' > $O/footage-retention.cfg; echo '*/5 * * * * old' > $O/footage-retention.cron
touch $O/footage-retention-2026.12.02-noarch.txz $M/var/log/packages/footage-retention-2026.12.02-noarch $M/boot/config/plugins/footage-retention.plg $M/var/log/plugins/footage-retention.plg
ln -s /nowhere $M/usr/local/sbin/footage-retention; echo "old line" > $M/var/log/footage-retention.log
N=$M/boot/config/plugins/nvr-footage-retention; mkdir -p $N/jobs; printf 'DISK="new"\n' > $N/jobs/yard.cfg; echo "new line" > $M/var/log/nvr-footage-retention.log
out=$(NVR_FR_MIGRATE_ROOT=$M $P/scripts/migrate)
check "jobs are moved"                             test -f $N/jobs/cams.cfg
check "a job the new name has isn't overwritten"   grep -q new $N/jobs/yard.cfg
check "state and kept items are moved"             test -f $N/state/cams.state -a -f $N/keep/cams.list
check "the global settings are moved and renamed"  grep -q LOG_LEVEL $N/nvr-footage-retention.cfg
check "the log is carried over"                    test "$(cat $M/var/log/nvr-footage-retention.log | tr '\n' ' ')" = "new line old line "
check "it says how many jobs moved"                grep -q '(1 job(s))' <<<"$out"
check "the old settings folder and cron are gone"  test ! -e $O
check "the old plugin is removed"                  test ! -e $M/boot/config/plugins/footage-retention.plg -a ! -e $M/var/log/plugins/footage-retention.plg -a ! -L $M/usr/local/sbin/footage-retention -a ! -e $M/var/log/packages/footage-retention-2026.12.02-noarch -a ! -e $M/usr/local/emhttp/plugins/footage-retention
check "a second run does nothing"                  test -z "$(NVR_FR_MIGRATE_ROOT=$M $P/scripts/migrate)"
rm -rf $M

echo; echo "######## validator parity"
bash "$REPO/tests/parity.sh" || status=1

echo; echo "container checks: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ] || status=1
exit $status
