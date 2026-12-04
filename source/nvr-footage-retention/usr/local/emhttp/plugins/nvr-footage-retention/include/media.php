<?php
/* nvr-footage-retention: one recording from a job's folder, for the Browse preview player.
 *   GET  media.php?JOB=<job>&PATH=<path relative to the job's folder>
 * Video and image types only, with byte ranges (206) so the player can seek. Read-only. The file must be a regular
 * file inside the job's folder once links are resolved (the same rule as deleting), and is never a link itself. */
require_once __DIR__ . '/common.php';

const MEDIA_TYPES = [
    'mp4' => 'video/mp4', 'm4v' => 'video/mp4', 'mov' => 'video/quicktime', 'webm' => 'video/webm', 'mkv' => 'video/x-matroska',
    'jpg' => 'image/jpeg', 'jpeg' => 'image/jpeg', 'png' => 'image/png', 'gif' => 'image/gif', 'webp' => 'image/webp',
];
const CHUNK = 1 << 20;

function refuse($code, $msg) {
    http_response_code($code); header('Content-Type: text/plain'); header('X-Content-Type-Options: nosniff');
    header("Content-Security-Policy: default-src 'none'; sandbox"); echo $msg; exit;
}

$job  = (string)($_GET['JOB'] ?? '');
$path = trim((string)($_GET['PATH'] ?? ''), '/');
if (!preg_match(RE_JOB, $job) || !is_file(JOB_DIR . "/$job.cfg")) refuse(404, 'no such job');
if (!valid_item($path)) refuse(400, 'invalid path');
$dir = job_dir(read_conf(JOB_DIR . "/$job.cfg", JOB_DEFAULTS));
if ($dir === false) refuse(404, "the job's folder is not available");
$file = "$dir/$path";
if (is_link($file)) refuse(403, 'links are not served');
$real = realpath($file);
if ($real === false || strpos($real, "$dir/") !== 0 || !is_file($real)) refuse(404, 'no such file');
$type = MEDIA_TYPES[strtolower(pathinfo($real, PATHINFO_EXTENSION))] ?? null;
if ($type === null) refuse(415, 'not a video or image');

// Streaming can take a while: don't hold the webGUI session (other requests would wait), and send as we read.
if (session_status() === PHP_SESSION_ACTIVE) session_write_close();
@set_time_limit(0);
while (ob_get_level()) ob_end_clean();

$size = filesize($real);
$start = 0; $end = $size - 1;
$range = $_SERVER['HTTP_RANGE'] ?? '';
if ($range !== '') {
    // One range only: bytes=a-b, bytes=a- or bytes=-n (the last n bytes).
    if (!preg_match('/^bytes=(\d*)-(\d*)/', $range, $m) || ($m[1] === '' && $m[2] === '')) {
        header("Content-Range: bytes */$size"); refuse(416, 'bad range');
    }
    if ($m[1] === '') { $start = max(0, $size - (int)$m[2]); }
    else { $start = (int)$m[1]; if ($m[2] !== '') $end = min((int)$m[2], $size - 1); }
    if ($start > $end || $start >= $size) { header("Content-Range: bytes */$size"); refuse(416, 'range not satisfiable'); }
    http_response_code(206);
    header("Content-Range: bytes $start-$end/$size");
}
header("Content-Type: $type");
header('Accept-Ranges: bytes');
header('Content-Length: ' . ($end - $start + 1));
header('Content-Disposition: inline; filename*=UTF-8\'\'' . rawurlencode(basename($real)));
header('Cache-Control: private, max-age=300');
header('X-Content-Type-Options: nosniff');
// Even opened on its own, what is served here can never run a script or load anything (it only plays in the page's
// own player, which this doesn't affect).
header("Content-Security-Policy: default-src 'none'; sandbox");
if (($_SERVER['REQUEST_METHOD'] ?? 'GET') === 'HEAD') exit;

$fh = fopen($real, 'rb');
if (!$fh) refuse(500, 'could not open the file');
fseek($fh, $start);
$left = $end - $start + 1;
while ($left > 0 && !connection_aborted()) {
    $buf = fread($fh, (int)min(CHUNK, $left));
    if ($buf === false || $buf === '') break;
    echo $buf;
    flush();
    $left -= strlen($buf);
}
fclose($fh);
