<?php
/* Validation of job settings, shared by exec.php and tests/parity.sh. Keep identical to the script's
 * validators and job_problem: tests/parity.sh feeds both the same values and fails on any disagreement. */

const RESERVED  = ['user0', 'disks', 'remotes', 'addons', 'rootshare'];

/* Validators: keep identical to the script's (tests/parity.sh checks they agree). Patterns that check a whole
 * value end in $/D: without D, $ also matches before a final newline, which bash's =~ doesn't. */
const NAME_PART = '[A-Za-z0-9][A-Za-z0-9._ ()+,@-]*';
const RE_JOB   = '/^[a-z0-9][a-z0-9_-]{0,39}$/D';
const RE_DISK  = '/^[A-Za-z0-9_-]+$/D';
const RE_REL   = '/^' . NAME_PART . '(\/' . NAME_PART . ')*$/D';
const RE_CRON  = '/^(disabled|global|[0-9*\/,-]+(\s+[0-9*\/,-]+){4})$/D';
const RE_MATCH = '/^[][A-Za-z0-9._*? ()+,@-]*(;[][A-Za-z0-9._*? ()+,@-]*)*$/D';
const RE_NOTIFY = '/^(none|global|errors|warnings|all|(error|warning|recovery|purge)(,(error|warning|recovery|purge))*)$/D';
const RE_INT   = '/^[0-9]{1,7}$/D';

/* A job's display name (NAME): any text up to 80 bytes, without control characters, " \ ` $ or spaces at either
 * end; '' = the job's ID. */
function valid_label($v) {
    return strlen($v) <= 80 && !preg_match('/[\x00-\x1f\x7f"\\\\`$]/', $v) && (string)$v === trim($v, ' ');
}
const RE_TIME_FORMAT = '/^([][A-Za-z0-9 ._,:\/@()+=#-]|\{(YYYY|MM|M|DD|D|hh|h|mm|ss|ap|\*)\})*$/D';

/* A recording time format: literal text and {tokens}; needs {YYYY}, {M} or {MM}, and {D} or {DD}; '' = built in. */
function valid_time_format($f) {
    if ($f === '') return true;
    return strlen($f) <= 120 && preg_match(RE_TIME_FORMAT, $f) && strpos($f, '{YYYY}') !== false
        && (strpos($f, '{M}') !== false || strpos($f, '{MM}') !== false) && (strpos($f, '{D}') !== false || strpos($f, '{DD}') !== false);
}

function valid_disk($d) { return $d === 'user' || (preg_match(RE_DISK, $d) && !in_array($d, RESERVED, true)); }

/* What is wrong with a job's settings, or ''. Same rules, in the same order, as the script's job_problem. */
function job_problem($c) {
    if (!valid_label($c['NAME'])) return 'invalid name: at most 80 characters, without quotes, backslashes, ` or $, and no spaces at either end';
    if (!valid_disk($c['DISK'])) return "invalid disk or pool '{$c['DISK']}'";
    if (!preg_match(RE_REL, $c['FOLDER'])) return "invalid folder '{$c['FOLDER']}'";
    if (!in_array($c['ENABLED'], ['yes', 'no'], true)) return "invalid enabled value '{$c['ENABLED']}'";
    foreach (['SIZE_LIMIT_GB', 'FREE_MIN', 'MAX_AGE_DAYS', 'KEEP_DAYS', 'HEADROOM_PCT', 'EMPTY_HOURS'] as $k)
        if (!preg_match(RE_INT, $c[$k])) return "invalid $k '{$c[$k]}'";
    if (!in_array($c['FREE_UNIT'], ['pct', 'gb'], true)) return "invalid free space unit '{$c['FREE_UNIT']}'";
    if ($c['FREE_UNIT'] === 'pct' && (int)$c['FREE_MIN'] > 90) return 'free space can be at most 90% of the disk';
    if ((int)$c['HEADROOM_PCT'] > 50) return 'headroom can be at most 50%';
    if ((int)$c['SIZE_LIMIT_GB'] === 0 && (int)$c['FREE_MIN'] === 0 && (int)$c['MAX_AGE_DAYS'] === 0)
        return 'set at least one limit: a folder size, free space on the disk, or a maximum age';
    if ((int)$c['MAX_AGE_DAYS'] > 0 && (int)$c['MAX_AGE_DAYS'] <= (int)$c['KEEP_DAYS'])
        return "the maximum age ({$c['MAX_AGE_DAYS']} days) must be more than the days always kept ({$c['KEEP_DAYS']})";
    if (!in_array($c['AGE_FROM'], ['name', 'mtime'], true)) return "invalid age source '{$c['AGE_FROM']}'";
    if (!preg_match(RE_JOB, $c['TIME_FORMAT']) || !isset(time_formats()[$c['TIME_FORMAT']])) return "the time format '{$c['TIME_FORMAT']}' doesn't exist";
    if (!in_array($c['UNREAD_NOTIFY'], ['error', 'info', 'none'], true)) return "invalid unreadable-names setting '{$c['UNREAD_NOTIFY']}'";
    if (!in_array($c['REMOVE_EMPTY'], ['yes', 'no'], true)) return "invalid remove-empty value '{$c['REMOVE_EMPTY']}'";
    if (!preg_match(RE_NOTIFY, $c['JOB_NOTIFY'])) return "invalid notification setting '{$c['JOB_NOTIFY']}'";
    if (!preg_match(RE_CRON, $c['SCHEDULE'])) return "invalid schedule '{$c['SCHEDULE']}'";
    if (!preg_match(RE_MATCH, $c['MATCH'])) return "invalid file patterns '{$c['MATCH']}'";
    return '';
}

/* A path chosen in Browse, relative to the job's folder: not empty, no . or .. parts, no line breaks or NULs.
 * Same as the script's valid_item, which checks it again (and that it resolves inside the folder) before deleting. */
function valid_item($p) {
    return is_string($p) && $p !== '' && $p[0] !== '/' && !preg_match('/[\n\0]/', $p)
        && strpos("/$p/", '/../') === false && strpos("/$p/", '/./') === false && strpos($p, '//') === false;
}
