<?php
/* nvr-footage-retention webGUI backend.
 *   GET  action=status               every job (settings, last result, footage statistics, running, live free space), the log
 *   GET  action=output&JOB=          the whole output of the job's last run or preview started from the page
 *   GET  action=tree&JOB=&PATH=[&SORT=]  one level of the job's folder from its last scan: sub-folders (total size, files,
 *                                    oldest and newest recording) and files (size, recording time). PATH '' = the top.
 *                                    Marks what is kept (kept) and folders holding kept items (holds), and lists every
 *                                    kept item with what it holds (keep)
 *   GET  action=clips&JOB=&PATH=[&SORT=]  every video under the folder PATH (in its sub-folders too) from the last
 *                                    scan, in the order SORT gives (see sort_desc): path, recording time, size, kept. At most
 *                                    CLIPS_MAX, the first in that order
 *   POST action=scan                 list the job's folder again (for Browse); deletes nothing
 *   POST action=delete-items         delete PATHS (JSON list of paths relative to the job's folder: files or folders)
 *   POST action=keep-items           OP=add: keep PATHS from every purge; OP=remove: stop keeping them
 *   POST action=save-job             create or update a job (NEW=1 to create), then re-apply the schedule
 *   POST action=delete-job           remove a job's settings (the footage is not touched)
 *   POST action=start                start a job in the background: MODE=run|preview|preview-all
 *   POST action=clear-log            empty the plugin's log file (syslog is not touched)
 *   POST action=save-settings        settings for all jobs: LOG_LEVEL=errors|warnings|purges|all, LOG_CLEAR_HOURS=0|1|6|12|24
 *                                    (clear the log every so many hours; 0 = never),
 *                                    LOG_CLEAR_DAYS=0|1|5|10|30 (what clearing removes: entries older than that; 0 = all), and notification
 *                                    delivery: NOTIFY_ROUTE=unraid|custom, NOTIFY_ERROR|WARNING|RECOVER|INFO=0-7,
 *                                    PREVIEW_SKIP=1-600 (seconds the player skips back and forward), and
 *                                    PREVIEW_AUTOPLAY=0|1 (clips start playing when opened), PREVIEW_MUTE=0|1 (the
 *                                    player opens muted), BROWSE_SORT (one of BROWSE_SORTS: the order Browse opens in),
 *                                    JOB_ORDER (job IDs, comma-separated: the order of the job cards),
 *                                    GLOBAL_SCHEDULE (cron or disabled) and GLOBAL_NOTIFY (kinds), for jobs set to global,
 *                                    START_WAIT=0-120 (minutes after the array starts that checks wait for their folder),
 *                                    PREVIEW_KEYS (the player's own shortcuts: action=key;... with each key URI-encoded)
 *   POST action=notify-test          KIND=error|warning|recovery|purge: send a test notification
 *   GET  action=test-format          PATH (a folder under /mnt), FORMAT ("" = any built-in format): which recording
 *                                    times the format reads from the folder's files (deletes nothing)
 *   POST action=save-formats         the user's own recording time formats: FORMATS (JSON list of {name, format});
 *                                    one a job still uses can't be removed
 * POSTs need csrf_token (checked by Unraid's local_prepend.php before this file runs). */
header('Content-Type: application/json');
require_once __DIR__ . '/common.php';

const LOG_TAIL  = 200;                // lines of the log in status
const OUTPUT_TAIL = 60;               // lines of a run's output in status (polled while a job runs)
const OUTPUT_MAX  = 16 * 1024 * 1024; // bytes action=output returns
const TREE_MAX  = 5000;               // entries one tree level returns (the rest are counted)
const CLIPS_MAX = 5000;               // videos a folder's preview plays (the oldest or newest in the folder)
const DELETE_MAX = 100000;            // paths one delete-items request may list
// Browse's orders: oldest or newest first everywhere, or the job folder's top level one way and everything inside
// its folders (sub-folders and files alike) the other way.
const BROWSE_SORTS = ['oldest', 'newest', 'oldest-newest', 'newest-oldest'];

// Whether SORT lists newest first at the job folder's top level ($top) or inside its folders (!$top).
function sort_desc($sort, $top) {
    if ($sort === 'newest') return true;
    if ($sort === 'oldest-newest') return !$top;
    if ($sort === 'newest-oldest') return $top;
    return false;   // oldest (or none)
}

function fail($msg, $code = 400) { http_response_code($code); echo json_encode(['error' => $msg]); exit; }

function write_conf($file, $c, $defaults) {
    @mkdir(dirname($file), 0755, true);
    $out = '';
    foreach ($defaults as $k => $_) {
        if (preg_match('/["\n\r]/', $c[$k])) fail("Invalid character in $k");
        $out .= $k . '="' . $c[$k] . "\"\n";
    }
    $tmp = $file . '.tmp';
    if (file_put_contents($tmp, $out) === false || !rename($tmp, $file)) fail('could not write ' . $file, 500);
}

function script($args) {
    exec(escapeshellarg(SCRIPT) . ' ' . implode(' ', array_map('escapeshellarg', $args)) . ' 2>&1', $out, $rc);
    return ['ok' => $rc === 0, 'output' => implode("\n", $out)];
}

function is_mounted($path) {
    static $mounts = null;
    if ($mounts === null) {
        $mounts = [];
        foreach (@file('/proc/mounts', FILE_IGNORE_NEW_LINES) ?: [] as $l) $mounts[explode(' ', $l)[1] ?? ''] = true;
    }
    return isset($mounts[$path]);
}

/* The saved card order (JOB_ORDER) with a job added at the end, or taken out. Before any order was saved the cards
 * are in ID order, so that becomes the order the new job is added to. */
function order_job($j, $add) {
    $g = read_conf(GLOBAL_CFG, GLOBAL_DEFAULTS);
    $ids = array_values(array_filter(explode(',', $g['JOB_ORDER']), 'strlen'));
    if ($add && !$ids) { $ids = job_names(); sort($ids); }
    $ids = array_values(array_filter($ids, fn($x) => $x !== $j && is_file(JOB_DIR . "/$x.cfg")));
    if ($add) $ids[] = $j;
    $g['JOB_ORDER'] = implode(',', $ids);
    write_conf(GLOBAL_CFG, $g, GLOBAL_DEFAULTS);
}

function job_names() {
    $j = [];
    foreach (glob(JOB_DIR . '/*.cfg') ?: [] as $f) {
        $n = basename($f, '.cfg');
        if (preg_match(RE_JOB, $n)) $j[] = $n;
    }
    sort($j);
    return $j;
}

function running($name) {   // the job holds its lock (a run or preview is going)
    $f = @fopen(RUN_DIR . "/$name.lock", 'c');
    if (!$f) return false;
    $free = flock($f, LOCK_EX | LOCK_NB);
    if ($free) flock($f, LOCK_UN);
    fclose($f);
    return !$free;
}

function tail_lines($file, $n) {
    $l = @file($file, FILE_IGNORE_NEW_LINES);
    return $l ? implode("\n", array_slice($l, -$n)) : '';
}

/* What Unraid's Settings -> Notifications has set up: the channels per importance, whether email has recipients,
 * the enabled agents. Shown next to the delivery settings. */
function unraid_notify() {
    $cfg = @parse_ini_file('/boot/config/plugins/dynamix/dynamix.cfg', true) ?: [];
    $n = $cfg['notify'] ?? [];
    $agents = array_map(fn($f) => basename($f, '.sh'), glob('/boot/config/plugins/dynamix/notifications/agents/*.sh') ?: []);
    return ['error' => (int)($n['alert'] ?? 7), 'warning' => (int)($n['warning'] ?? 1),
            'recovery' => (int)($n['normal'] ?? 1), 'purge' => (int)($n['normal'] ?? 1),
            'email' => trim((string)($cfg['ssmtp']['RcptTo'] ?? '')) !== '', 'agents' => $agents];
}

/* The PATHS of a POST (a JSON list of paths relative to the job's folder), checked, written NUL-separated to a
 * temporary file for the script. The caller removes it. */
function paths_file($j, $what) {
    $paths = json_decode((string)($_POST['PATHS'] ?? ''), true);
    if (!is_array($paths) || !$paths) fail('nothing selected');
    if (count($paths) > DELETE_MAX) fail('too many items selected at once');
    foreach ($paths as $p) if (!is_string($p) || !valid_item(trim($p, '/'))) fail('invalid path in the selection');
    @mkdir(RUN_DIR, 0755, true);
    $list = tempnam(RUN_DIR, "$j.$what.");
    file_put_contents($list, implode("\0", array_map(fn($p) => trim($p, '/'), $paths)) . "\0");
    return $list;
}

function need_job() {
    $j = $_REQUEST['JOB'] ?? '';
    if (!preg_match(RE_JOB, $j) || !is_file(JOB_DIR . "/$j.cfg")) fail('no such job');
    return $j;
}

$action = $_REQUEST['action'] ?? '';
$post = ($_SERVER['REQUEST_METHOD'] ?? 'GET') === 'POST';
if (in_array($action, ['save-job', 'delete-job', 'start', 'clear-log', 'scan', 'delete-items', 'keep-items', 'save-settings', 'notify-test', 'save-formats'], true) && !$post) fail('POST required', 405);

switch ($action) {

case 'status':
    $jobs = [];
    foreach (job_names() as $n) {
        $c = read_conf(JOB_DIR . "/$n.cfg", JOB_DEFAULTS);
        $path = "/mnt/{$c['DISK']}/{$c['FOLDER']}";
        $real = valid_disk($c['DISK']) && preg_match(RE_REL, $c['FOLDER']) ? realpath($path) : false;
        $exists = $real !== false && is_dir($real);
        $out = RUN_DIR . "/$n.out";
        $jobs[] = [
            'name' => $n, 'cfg' => $c, 'state' => read_conf(STATE_DIR . "/$n.state", STATE_DEFAULTS),
            'problem' => job_problem($c), 'path' => $path, 'exists' => $exists,
            'disk_size' => $exists ? (int)@disk_total_space($real) : 0,
            'disk_free' => $exists ? (int)@disk_free_space($real) : 0,
            'running' => running($n), 'kept' => count(keep_list($n)),
            'out' => is_file($out) ? tail_lines($out, OUTPUT_TAIL) : '',
            'out_mode' => trim((string)@file_get_contents(RUN_DIR . "/$n.mode")),
            'out_lines' => is_file($out) ? count(@file($out) ?: []) : 0,
        ];
    }
    // In the order the cards were dragged into (JOB_ORDER); jobs not in it follow, by ID.
    $settings = read_conf(GLOBAL_CFG, GLOBAL_DEFAULTS);
    $rank = array_flip(array_filter(explode(',', $settings['JOB_ORDER']), 'strlen'));
    usort($jobs, fn($a, $b) => [$rank[$a['name']] ?? PHP_INT_MAX, $a['name']] <=> [$rank[$b['name']] ?? PHP_INT_MAX, $b['name']]);
    echo json_encode(['jobs' => $jobs, 'log' => tail_lines(LOG, LOG_TAIL), 'now' => time(), 'array' => array_started(),
                      'settings' => $settings, 'unraid_notify' => unraid_notify(),
                      'formats' => array_map(function ($id, $f) { return ['id' => $id] + $f; }, array_keys(time_formats()), time_formats())]);
    break;

case 'output':
    $j = need_job();
    $out = (string)@file_get_contents(RUN_DIR . "/$j.out", false, null, 0, OUTPUT_MAX);
    echo json_encode(['output' => $out]);
    break;

case 'tree':
    $j = need_job();
    $path = trim((string)($_GET['PATH'] ?? ''), '/');
    if ($path !== '' && !valid_item($path)) fail('invalid path');
    $scan = RUN_DIR . "/$j.scan";
    if (!is_file($scan)) { echo json_encode(['needs_scan' => true]); break; }
    // Records: key TAB mtime TAB bytes TAB deletable TAB path, NUL-terminated, oldest first (see the script's scan).
    $pre = $path === '' ? '' : "$path/";
    $plen = strlen($pre);
    $dirs = []; $files = []; $total = 0; $count = 0;
    $keep = keep_list($j);
    $kinfo = [];
    foreach ($keep as $k => $_) $kinfo[$k] = ['path' => $k, 'bytes' => 0, 'files' => 0];
    $level_kept = $path !== '' && kept_by($keep, $path) !== null;
    $holds = [];   // folder name at this level => kept items inside it
    foreach ($keep as $k => $_) {
        if ($plen && strncmp($k, $pre, $plen) !== 0) continue;
        $r = substr($k, $plen); $s = strpos($r, '/');
        if ($s !== false) $holds[substr($r, 0, $s)] = ($holds[substr($r, 0, $s)] ?? 0) + 1;
    }
    $fh = fopen($scan, 'r');
    $buf = '';
    while (!feof($fh)) {
        $buf .= fread($fh, 1 << 20);
        $recs = explode("\0", $buf);
        $buf = feof($fh) ? '' : array_pop($recs);
        foreach ($recs as $r) {
            if ($r === '') continue;
            $p = explode("\t", $r, 5);
            if (count($p) < 5) continue;
            [$key, $mt, $bytes, $match, $rel] = $p;
            $bytes = (int)$bytes; $key = (int)$key;
            if ($keep && ($k = kept_by($keep, $rel)) !== null) { $kinfo[$k]['bytes'] += $bytes; $kinfo[$k]['files']++; }
            if ($plen && strncmp($rel, $pre, $plen) !== 0) continue;
            $rest = substr($rel, $plen);
            $total += $bytes; $count++;
            $slash = strpos($rest, '/');
            if ($slash === false) {
                $files[] = ['name' => $rest, 'bytes' => $bytes, 'key' => $key, 'footage' => $match === '1',
                            'kept' => $level_kept || isset($keep[$rel])];
            } else {
                $d = substr($rest, 0, $slash);
                if (!isset($dirs[$d])) $dirs[$d] = ['name' => $d, 'bytes' => 0, 'files' => 0, 'oldest' => $key, 'newest' => $key,
                                                    'kept' => $level_kept || isset($keep[$pre . $d]), 'holds' => $holds[$d] ?? 0];
                $dirs[$d]['bytes'] += $bytes; $dirs[$d]['files']++;
                if ($key < $dirs[$d]['oldest']) $dirs[$d]['oldest'] = $key;
                if ($key > $dirs[$d]['newest']) $dirs[$d]['newest'] = $key;
            }
        }
    }
    fclose($fh);
    $dirs = array_values($dirs);
    usort($dirs, fn($a, $b) => strnatcasecmp($a['name'], $b['name']));
    usort($files, fn($a, $b) => $a['key'] <=> $b['key'] ?: strnatcasecmp($a['name'], $b['name']));   // oldest recording first
    if (sort_desc($_GET['SORT'] ?? '', $path === '')) { $dirs = array_reverse($dirs); $files = array_reverse($files); }   // newest first
    $more = max(0, count($dirs) + count($files) - TREE_MAX);
    if ($more) $files = array_slice($files, 0, max(0, TREE_MAX - count($dirs)));
    // A kept item with no files: an empty folder, or gone (deleted or renamed outside the plugin).
    $real = job_dir(read_conf(JOB_DIR . "/$j.cfg", JOB_DEFAULTS));
    foreach ($kinfo as &$ki) $ki['exists'] = $real !== false && ($ki['files'] > 0 || file_exists("$real/{$ki['path']}"));
    unset($ki);
    echo json_encode(['path' => $path, 'dirs' => $dirs, 'files' => $files, 'more' => $more,
                      'bytes' => $total, 'count' => $count, 'scanned' => filemtime($scan), 'keep' => array_values($kinfo)]);
    break;

case 'clips':
    $j = need_job();
    $path = trim((string)($_GET['PATH'] ?? ''), '/');
    if ($path !== '' && !valid_item($path)) fail('invalid path');
    $scan = RUN_DIR . "/$j.scan";
    if (!is_file($scan)) { echo json_encode(['needs_scan' => true]); break; }
    $pre = $path === '' ? '' : "$path/";
    $plen = strlen($pre);
    $keep = keep_list($j);
    $clips = [];
    $fh = fopen($scan, 'r');
    $buf = '';
    while (!feof($fh)) {
        $buf .= fread($fh, 1 << 20);
        $recs = explode("\0", $buf);
        $buf = feof($fh) ? '' : array_pop($recs);
        foreach ($recs as $r) {
            if ($r === '') continue;
            $p = explode("\t", $r, 5);
            if (count($p) < 5) continue;
            $rel = $p[4];
            if ($plen && strncmp($rel, $pre, $plen) !== 0) continue;
            if (!preg_match('/\.(mp4|m4v|mov|webm|mkv)$/i', $rel) || preg_match('#(^|/)\.#', $rel)) continue;
            $clips[] = ['path' => $rel, 'key' => (int)$p[0], 'bytes' => (int)$p[2], 'kept' => $keep && kept_by($keep, $rel) !== null];
        }
    }
    fclose($fh);
    $sort = $_GET['SORT'] ?? '';
    $in = sort_desc($sort, false) ? -1 : 1;   // inside the job's folders
    if ($path === '' && sort_desc($sort, true) !== sort_desc($sort, false)) {
        // The top level and inside go opposite ways: as the tree shows them, the top level's folders by name, each
        // with its videos in the inside order, then the videos at the top level by recording time.
        $top = sort_desc($sort, true) ? -1 : 1;
        $grp = fn($c) => ($s = strpos($c['path'], '/')) === false ? null : substr($c['path'], 0, $s);
        usort($clips, function ($a, $b) use ($grp, $top, $in) {
            $ga = $grp($a); $gb = $grp($b);
            if ($ga !== $gb) {
                if ($ga === null || $gb === null) return $ga === null ? 1 : -1;   // folders before the top's own videos
                return $top * strnatcasecmp($ga, $gb);
            }
            $d = $ga === null ? $top : $in;
            return $d * ($a['key'] <=> $b['key'] ?: strnatcasecmp($a['path'], $b['path']));
        });
    } else {
        usort($clips, fn($a, $b) => $in * ($a['key'] <=> $b['key'] ?: strnatcasecmp($a['path'], $b['path'])));
    }
    $more = max(0, count($clips) - CLIPS_MAX);
    echo json_encode(['path' => $path, 'clips' => array_slice($clips, 0, CLIPS_MAX), 'more' => $more]);
    break;

case 'scan':
    $j = need_job();
    $r = script(['scan', $j]);
    if (!$r['ok']) fail($r['output'] ?: 'scan failed');
    echo json_encode(['ok' => true, 'output' => $r['output']]);
    break;

case 'delete-items':
    $j = need_job();
    $list = paths_file($j, 'delete');
    if (running($j)) { @unlink($list); fail("$j is running; try again when it has finished"); }
    $r = script(['delete', $j, '--from-file', $list]);
    @unlink($list);
    if (!$r['ok']) fail($r['output'] ?: 'delete failed');
    echo json_encode(['ok' => true, 'output' => $r['output']]);
    break;

case 'keep-items':
    $j = need_job();
    $op = (string)($_POST['OP'] ?? '');
    if (!in_array($op, ['add', 'remove'], true)) fail('invalid operation');
    $list = paths_file($j, 'keep');
    $r = script(['keep', $j, $op, '--from-file', $list]);
    @unlink($list);
    if (!$r['ok']) fail($r['output'] ?: 'could not change what is kept');
    echo json_encode(['ok' => true, 'output' => $r['output']]);
    break;

case 'save-job':
    $new = ($_POST['NEW'] ?? '') === '1';
    $name = trim((string)($_POST['NAME'] ?? ''));
    $j = (string)($_POST['JOB'] ?? '');
    if ($new && $j === '') {
        // A new job's ID (its file name, fixed for good) is made from its name: lowercase letters, digits and -.
        if ($name === '') fail('Enter a name for the job');
        $base = substr(trim(preg_replace('/[^a-z0-9]+/', '-', strtolower($name)), '-'), 0, 32);
        if ($base === '' || !preg_match(RE_JOB, $base)) $base = 'job';
        $j = $base;
        for ($n = 2; is_file(JOB_DIR . "/$j.cfg"); $n++) $j = "$base-$n";
    }
    if (!preg_match(RE_JOB, $j)) fail('invalid job ID');
    $file = JOB_DIR . "/$j.cfg";
    if ($new && is_file($file)) fail("A job with the ID $j already exists");
    // Names are what people tell jobs apart by: no two the same (letter case aside).
    if ($name !== '') foreach (glob(JOB_DIR . '/*.cfg') ?: [] as $other) {
        $oid = basename($other, '.cfg');
        if ($oid === $j) continue;
        $on = read_conf($other, JOB_DEFAULTS)['NAME'] ?: $oid;
        if (strcasecmp($on, $name) === 0) fail("Another job is already named $name");
    }
    $_POST['NAME'] = $name;
    if (!$new && !is_file($file)) fail('no such job');
    $c = $new ? JOB_DEFAULTS : read_conf($file, JOB_DEFAULTS);
    foreach (JOB_DEFAULTS as $k => $_) if (isset($_POST[$k])) $c[$k] = trim((string)$_POST[$k]);
    // Patterns arrive one per line from the page; stored with ";" between them.
    if (isset($_POST['MATCH_LINES'])) {
        $p = array_filter(array_map('trim', preg_split('/\r?\n/', (string)$_POST['MATCH_LINES'])), 'strlen');
        foreach ($p as $x) if (strpos($x, ';') !== false) fail('File patterns can\'t contain ;');
        $c['MATCH'] = implode(';', $p);
    }
    $c['FOLDER'] = trim($c['FOLDER'], '/');
    if (($p = job_problem($c)) !== '') fail(ucfirst($p));
    write_conf($file, $c, JOB_DEFAULTS);
    if ($new) order_job($j, true);   // a new job's card goes at the bottom
    $sched = script(['apply-schedule']);
    $chk = script(['check', $j]);
    echo json_encode(['ok' => true, 'job' => $j, 'warning' => $chk['ok'] ? '' : $chk['output'], 'schedule' => $sched['output']]);
    break;

case 'set-enabled':   // the job menu's Disable / Enable: only ENABLED changes. A job that needs attention can be
                      // enabled: it stays unscheduled and shows red until fixed, but its error notifications resume
    $j = need_job();
    $on = ($_POST['ENABLED'] ?? '') === 'yes';
    if (!$on && ($_POST['ENABLED'] ?? '') !== 'no') fail('invalid enabled value');
    $file = JOB_DIR . "/$j.cfg";
    $c = read_conf($file, JOB_DEFAULTS);
    $c['ENABLED'] = $on ? 'yes' : 'no';
    write_conf($file, $c, JOB_DEFAULTS);
    script(['apply-schedule']);
    echo json_encode(['ok' => true]);
    break;

case 'delete-job':
    $j = need_job();
    if (running($j)) fail("$j is running; try again when it has finished");
    @unlink(JOB_DIR . "/$j.cfg");
    @unlink(STATE_DIR . "/$j.state");
    @unlink(KEEP_DIR . "/$j.list");
    foreach (['out', 'mode', 'scan', 'scan.unread', 'plan', 'lock', 'running', 'stuck'] as $x) @unlink(RUN_DIR . "/$j.$x");
    order_job($j, false);
    script(['apply-schedule']);
    echo json_encode(['ok' => true]);
    break;

case 'start':
    $j = need_job();
    $mode = $_POST['MODE'] ?? '';
    $args = ['run' => ['run', $j], 'preview' => ['preview', $j], 'preview-all' => ['preview', $j, '--all']][$mode] ?? null;
    if ($args === null) fail('invalid mode');
    if (!array_started()) fail("The array isn't started");
    if (running($j)) fail("$j is already running");
    if ($mode === 'run' && read_conf(JOB_DIR . "/$j.cfg", JOB_DEFAULTS)['ENABLED'] !== 'yes') fail("$j is disabled: enable it from its menu first");
    @mkdir(RUN_DIR, 0755, true);
    file_put_contents(RUN_DIR . "/$j.mode", $mode === 'run' ? 'run' : 'preview');
    $cmd = escapeshellarg(SCRIPT) . ' ' . implode(' ', array_map('escapeshellarg', $args));
    exec('setsid nohup ' . $cmd . ' > ' . escapeshellarg(RUN_DIR . "/$j.out") . ' 2>&1 < /dev/null &');
    usleep(300000);
    echo json_encode(['ok' => true]);
    break;

case 'test-format':
    $path = (string)($_GET['PATH'] ?? ''); $fmt = trim((string)($_GET['FORMAT'] ?? ''));
    if (strpos($path, '/mnt/') !== 0 || preg_match('/[\n\0]/', $path)) fail('Choose a folder on a disk or pool, under /mnt');
    if (!valid_time_format($fmt)) fail('Invalid time format');
    echo json_encode(script(['test-format', $path, $fmt]));
    break;

case 'save-formats':
    $list = json_decode((string)($_POST['FORMATS'] ?? ''), true);
    if (!is_array($list)) fail('FORMATS must be a JSON list');
    $out = ''; $seen = [];
    foreach ($list as $f) {
        $n = trim((string)($f['name'] ?? '')); $fmt = trim((string)($f['format'] ?? ''));
        if (!preg_match(RE_JOB, $n)) fail("Format name '$n': 1-40 lowercase letters, digits, - and _, starting with a letter or digit");
        if (isset(BUILTIN_FORMATS[$n])) fail("$n is the name of a built-in format");
        if (isset($seen[$n])) fail("Two formats are named $n");
        if ($fmt === '' || !valid_time_format($fmt))
            fail("Format $n: use {YYYY}, {MM} or {M} and {DD} or {D}, with optional {hh} or {h}, {mm}, {ss}, {ap} and {*}; other characters: letters, digits, spaces and . _ , : / @ ( ) + = # - [ ]");
        $seen[$n] = true; $out .= "$n\t$fmt\n";
    }
    foreach (job_names() as $j) {   // a format still in use stays
        $t = read_conf(JOB_DIR . "/$j.cfg", JOB_DEFAULTS)['TIME_FORMAT'];
        if (!isset(BUILTIN_FORMATS[$t]) && isset(time_formats()[$t]) && !isset($seen[$t])) fail("The format $t is used by the job $j: pick another format there first");
    }
    @mkdir(CFG_DIR, 0755, true);
    if ($out === '') { if (is_file(FORMATS_FILE) && !unlink(FORMATS_FILE)) fail('could not write ' . FORMATS_FILE, 500); }
    elseif (file_put_contents(FORMATS_FILE . '.tmp', $out) === false || !rename(FORMATS_FILE . '.tmp', FORMATS_FILE)) fail('could not write ' . FORMATS_FILE, 500);
    echo json_encode(['ok' => true]);
    break;

case 'save-settings':
    $g = read_conf(GLOBAL_CFG, GLOBAL_DEFAULTS);
    foreach (GLOBAL_DEFAULTS as $k => $_) if (isset($_POST[$k])) $g[$k] = trim((string)$_POST[$k]);
    if (!in_array($g['LOG_LEVEL'], LOG_LEVELS, true)) fail('invalid log level');
    if (!in_array($g['LOG_CLEAR_HOURS'], ['0', '1', '6', '12', '24'], true)) fail('invalid log clearing: every 1, 6, 12 or 24 hours, or 0 (never)');
    if (!in_array($g['LOG_CLEAR_DAYS'], ['0', '1', '5', '10', '30'], true)) fail('invalid age of log entries to clear: 1, 5, 10 or 30 days, or 0 (any)');
    if (!in_array($g['NOTIFY_ROUTE'], ['unraid', 'custom'], true)) fail('invalid notification delivery');
    foreach (['NOTIFY_ERROR', 'NOTIFY_WARNING', 'NOTIFY_RECOVER', 'NOTIFY_INFO'] as $k) if (!preg_match('/^[0-7]$/D', $g[$k])) fail("invalid $k");
    if (!preg_match('/^[1-9][0-9]{0,2}$/D', $g['PREVIEW_SKIP']) || (int)$g['PREVIEW_SKIP'] > 600) fail('invalid skip: 1 to 600 seconds');
    foreach (['PREVIEW_AUTOPLAY', 'PREVIEW_MUTE'] as $k) if (!preg_match('/^[01]$/D', $g[$k])) fail("invalid $k");
    if (!in_array($g['BROWSE_SORT'], BROWSE_SORTS, true)) fail('invalid BROWSE_SORT');
    if (!preg_match('/^[0-9]{1,3}$/D', $g['START_WAIT']) || (int)$g['START_WAIT'] > 120) fail('invalid wait after the array starts: 0 to 120 minutes');
    if (!preg_match(RE_CRON, $g['GLOBAL_SCHEDULE']) || $g['GLOBAL_SCHEDULE'] === 'global') fail('Invalid global schedule \'' . $g['GLOBAL_SCHEDULE'] . '\'');
    if (!preg_match(RE_NOTIFY, $g['GLOBAL_NOTIFY']) || $g['GLOBAL_NOTIFY'] === 'global') fail('Invalid global notifications');
    if (strlen($g['JOB_ORDER']) > 4000 || !preg_match('/^([a-z0-9][a-z0-9_-]{0,39}(,[a-z0-9][a-z0-9_-]{0,39})*)?$/D', $g['JOB_ORDER'])) fail('invalid JOB_ORDER');
    if (strlen($g['PREVIEW_KEYS']) > 1000 || !preg_match('/^([a-z]+=[A-Za-z0-9%._-]+(;[a-z]+=[A-Za-z0-9%._-]+)*)?$/D', $g['PREVIEW_KEYS'])) fail('invalid PREVIEW_KEYS');
    write_conf(GLOBAL_CFG, $g, GLOBAL_DEFAULTS);
    if (isset($_POST['GLOBAL_SCHEDULE'])) script(['apply-schedule']);   // the global schedule's cron line
    if (isset($_POST['LOG_CLEAR_HOURS'])) script(['apply-schedule']);   // the log clearing's cron line
    echo json_encode(['ok' => true]);
    break;

case 'notify-test':
    $kind = (string)($_POST['KIND'] ?? '');
    if (!in_array($kind, ['error', 'warning', 'recovery', 'purge'], true)) fail('invalid kind');
    $r = script(['notify-test', $kind]);
    if (!$r['ok']) fail($r['output'] ?: 'could not send');
    echo json_encode(['ok' => true]);
    break;

case 'clear-log':
    @file_put_contents(LOG, '');
    echo json_encode(['ok' => true]);
    break;

default:
    fail('unknown action');
}
