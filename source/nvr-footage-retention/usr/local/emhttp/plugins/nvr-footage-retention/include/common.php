<?php
/* Paths, job defaults and the config reader, shared by exec.php and media.php. Sends no output. */
require_once __DIR__ . '/validate.php';

const PLUGIN    = 'nvr-footage-retention';
const CFG_DIR   = '/boot/config/plugins/' . PLUGIN;
const JOB_DIR   = CFG_DIR . '/jobs';
const STATE_DIR = CFG_DIR . '/state';
const KEEP_DIR  = CFG_DIR . '/keep';    // <job>.list: files and folders kept from purges, one relative path a line
const SCRIPT    = '/usr/local/emhttp/plugins/' . PLUGIN . '/scripts/' . PLUGIN;
const RUN_DIR   = '/var/run/' . PLUGIN;
const LOG       = '/var/log/' . PLUGIN . '.log';
const GLOBAL_CFG = CFG_DIR . '/' . PLUGIN . '.cfg';   // settings for all jobs
const FORMATS_FILE = CFG_DIR . '/time-formats.list';   // the user's own recording time formats: "name<TAB>format" a line
/* Built-in recording time formats: same as the script's builtin_format. auto: any of them (the script's own rules).
 * Listed generic first, then by NVR, each group A-Z, then auto (a catch-all) last: the page and the editor show
 * them in this order, and a new job from the page gets the first. */
const BUILTIN_FORMATS = [
    'iso'     => ['Date and time with dashes', '{YYYY}-{MM}-{DD}_{hh}-{mm}-{ss}'],
    'compact' => ['Digits only', '{YYYY}{MM}{DD}_{hh}{mm}{ss}'],
    'iso-t'   => ['ISO 8601', '{YYYY}-{MM}-{DD}T{hh}:{mm}:{ss}'],
    'dahua'   => ['Dahua (FTP)', '{YYYY}-{MM}-{DD}/{*}/{*}/{*}/{hh}.{mm}.{ss}', '2026-12-02/001/dav/20/20.22.57-20.37.57[M][0@0][0].dav'],
    'frigate' => ['Frigate', '{YYYY}-{MM}-{DD}/{hh}/{*}/{mm}.{ss}', '2026-12-02/20/front/22.57.mp4'],
    'reolink' => ['Reolink (FTP)', '{YYYY}{MM}{DD}{hh}{mm}{ss}', 'Driveway_00_20261202202257.mp4'],
    'unifi'   => ['UniFi Protect', '{M}-{D}-{YYYY}, {h}.{mm}.{ss}{ap}'],
    'auto'    => ['Any built-in format', ''],
];
/* Every format a job can pick: id => [label, format, built in]. The user's own are read as data, like the jobs. */
// The user's own formats first, in their order (the file's, set by dragging them on the page), then the built-in ones.
function time_formats() {
    $own = [];
    foreach (is_file(FORMATS_FILE) ? file(FORMATS_FILE, FILE_IGNORE_NEW_LINES) : [] as $line) {
        $p = explode("\t", $line, 2);
        if (count($p) === 2 && preg_match(RE_JOB, $p[0]) && !isset(BUILTIN_FORMATS[$p[0]]) && !isset($own[$p[0]]) && $p[1] !== '' && valid_time_format($p[1]))
            $own[$p[0]] = ['label' => $p[0], 'format' => $p[1], 'builtin' => false];
    }
    foreach (BUILTIN_FORMATS as $id => $f) $own[$id] = ['label' => $f[0], 'format' => $f[1], 'builtin' => true] + (isset($f[2]) ? ['example' => $f[2]] : []);
    return $own;
}
const GLOBAL_DEFAULTS = ['LOG_LEVEL' => 'purges',   // same defaults as the script
    'GLOBAL_SCHEDULE' => '*/15 * * * *', 'GLOBAL_NOTIFY' => 'error,warning',   // for jobs set to use them (SCHEDULE/JOB_NOTIFY=global)
    'LOG_CLEAR_HOURS' => '24',  // a cron line clears the log every 1, 6, 12 or 24 hours, or 0 (never)
    'LOG_CLEAR_DAYS' => '5',    // ... removing the entries older than 1, 5, 10 or 30 days, or 0 (every entry)
    'START_WAIT' => '10',       // minutes after the array starts that a check waits for its disk or folder (0-120; 0 = no wait)
    'NOTIFY_ROUTE' => 'unraid', 'NOTIFY_ERROR' => '7', 'NOTIFY_WARNING' => '7', 'NOTIFY_RECOVER' => '7', 'NOTIFY_INFO' => '1',
    'PREVIEW_SKIP' => '5',      // seconds the player's back and forward buttons jump (the page only; the script doesn't use it)
    'PREVIEW_AUTOPLAY' => '1',  // 1: a clip starts playing when the player opens it (the page only)
    'PREVIEW_MUTE' => '1',      // 1: the player opens muted (the page only)
    'BROWSE_SORT' => 'oldest',  // the order Browse opens in: oldest|newest|oldest-newest|newest-oldest (the page only)
    'PREVIEW_KEYS' => '',
    'JOB_ORDER' => ''];         // the order of the job cards: job IDs, comma-separated (others follow by ID; the page only)      // the player's shortcuts that differ from the defaults: action=key;... (key URI-encoded; the page only)
const LOG_LEVELS = ['errors', 'warnings', 'purges', 'all'];

/* Same defaults as the script's job_defaults. */
const JOB_DEFAULTS = [
    'NAME' => '',   // the name shown for the job; '' = its ID (the file name, which never changes)
    'ENABLED' => 'yes', 'DISK' => '', 'FOLDER' => '',
    'SIZE_LIMIT_GB' => '0', 'FREE_MIN' => '0', 'FREE_UNIT' => 'pct', 'MAX_AGE_DAYS' => '0',
    'KEEP_DAYS' => '1', 'HEADROOM_PCT' => '5', 'AGE_FROM' => 'name', 'TIME_FORMAT' => 'unifi', 'UNREAD_NOTIFY' => 'error', 'MATCH' => '', 'REMOVE_EMPTY' => 'yes', 'EMPTY_HOURS' => '1',
    'SCHEDULE' => '*/15 * * * *', 'JOB_NOTIFY' => 'error,warning',
];
const STATE_DEFAULTS = ['LAST_RUN' => '', 'LAST_RESULT' => '', 'LAST_SUMMARY' => '', 'LAST_PURGE' => '', 'LAST_PURGE_SUMMARY' => '',
    'STAT_TIME' => '', 'STAT_BYTES' => '', 'STAT_FILES' => '', 'STAT_OLDEST' => '', 'STAT_NEWEST' => '', 'STAT_RATE' => '',
    'STAT_UNREAD' => '', 'LAST_UNREAD' => ''];

/* Same format the script reads: KEY="value" per line, parsed (never sourced/eval'd). */
function read_conf($file, $defaults) {
    $c = $defaults;
    foreach (@file($file, FILE_IGNORE_NEW_LINES) ?: [] as $line) {
        if (!preg_match('/^\s*([A-Z_]+)=(.*)$/', $line, $m) || !array_key_exists($m[1], $defaults)) continue;
        $v = $m[2];
        if (preg_match('/^"(.*)"$/', $v, $q) || preg_match("/^'(.*)'$/", $v, $q)) $v = $q[1];
        $c[$m[1]] = $v;
    }
    return $c;
}

/* The job's kept items (chosen in Browse; the script's keep command writes the list), as path => true. */
function keep_list($job) {
    $k = [];
    foreach (@file(KEEP_DIR . "/$job.list", FILE_IGNORE_NEW_LINES) ?: [] as $l) if (valid_item($l)) $k[$l] = true;
    return $k;
}

/* The kept entry that covers a path (the path itself or one of its folders), or null. */
function kept_by($keep, $p) {
    while (true) {
        if (isset($keep[$p])) return $p;
        $s = strrpos($p, '/');
        if ($s === false) return null;
        $p = substr($p, 0, $s);
    }
}

/* The job's folder with links resolved, if it is a folder at least one level below a disk under /mnt; else false.
 * Same rule as the script's resolve_dir. */
function job_dir($c) {
    if (job_problem($c) !== '') return false;
    $real = realpath("/mnt/{$c['DISK']}/{$c['FOLDER']}");
    if ($real === false || !is_dir($real) || !preg_match('#^/mnt/[^/]+/.+#', $real)
        || preg_match('#^/mnt/(user0|disks|remotes|addons|rootshare)/#', $real)) return false;
    return $real;
}

// Jobs only run while the array is started (pools and disks are unmounted when it's stopped). Without Unraid's
// var.ini (not Unraid, or the test container) the array counts as started; same rule as the script.
function array_started() {
    $ini = getenv('FOOTAGE_RETENTION_VAR_INI') ?: '/var/local/emhttp/var.ini';
    if (!is_file($ini)) return true;
    return preg_match('/^mdState="STARTED"$/m', (string)@file_get_contents($ini)) === 1;
}
