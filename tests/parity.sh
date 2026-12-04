#!/bin/bash
# shellcheck disable=SC2016  # $... in single quotes is PHP code, on purpose
# Feeds the same values to the script's validators and to PHP's, and fails on any disagreement.
set -u
P=/usr/local/emhttp/plugins/nvr-footage-retention
S=$P/scripts/nvr-footage-retention
# The script's validator definitions, without running its command dispatch.
eval "$(sed -n '/^NAME_PART=/,/^valid_int()/p' "$S")"
fails=0
php_check() {  # kind value: prints 1 or 0
  php -r '
    require $argv[3];
    $v = $argv[2];
    switch ($argv[1]) {
      case "job": echo preg_match(RE_JOB, $v) ? 1 : 0; break;
      case "disk": echo valid_disk($v) ? 1 : 0; break;
      case "rel": echo preg_match(RE_REL, $v) ? 1 : 0; break;
      case "cron": echo preg_match(RE_CRON, $v) ? 1 : 0; break;
      case "match": echo preg_match(RE_MATCH, $v) ? 1 : 0; break;
      case "int": echo preg_match(RE_INT, $v) ? 1 : 0; break;
      case "notify": echo preg_match(RE_NOTIFY, $v) ? 1 : 0; break;
      case "timefmt": echo valid_time_format($v) ? 1 : 0; break;
      case "label": echo valid_label($v) ? 1 : 0; break;
    }' -- "$1" "$2" "$P/include/validate.php" 2>/dev/null
}
case_() {  # kind value
  local sh ph f
  case $1 in job) f=valid_job_name ;; disk) f=valid_disk ;; rel) f=valid_rel ;; cron) f=valid_cron ;; match) f=valid_match ;; int) f=valid_int ;; notify) f=valid_notify ;; timefmt) f=valid_time_format ;; label) f=valid_label ;; esac
  if $f "$2"; then sh=1; else sh=0; fi
  ph=$(php_check "$1" "$2")
  if [ "$sh" != "$ph" ]; then fails=$((fails+1)); printf '  DIFF  %s %q: script=%s php=%s\n' "$1" "$2" "$sh" "$ph"; fi
}
NL=$'\n'
for v in cams a-b_1 Cams -x "" "a${NL}" "$(printf 'x%.0s' {1..41})"; do case_ job "$v"; done
for v in disk1 cache my-pool user user0 disks remotes "" ".." "a/b" "a b" "x${NL}"; do case_ disk "$v"; done
for v in cams "cams/UniFi" "My Share/UniFi (1)" "a/../b" "../a" "/abs" "a/" "a//b" ".hidden" "a${NL}" "a/.b" "x;y" 'a$(b)'; do case_ rel "$v"; done
for v in disabled global Global "*/15 * * * *" "0 3 * * 1-5" "0 3 * *" "* * * * * *" "0 3 * * *;0 4 * * *" "*/5 * * * *${NL}" "0 3 * * mon"; do case_ cron "$v"; done
for v in "" "*.mp4" "*.mp4;*.jpg" "clip [0-9]*.mp4" "a;;b" '$(x)' "a${NL}b" "*.mp4${NL}" 'a`b`' "a|b" "a\\b"; do case_ match "$v"; done
for v in none global "global,error" errors warnings all error "error,warning" "error,warning,recovery,purge" purge "" "error," ",error" "error,,warning" "Error" "error warning" "error${NL}" "alert"; do case_ notify "$v"; done
for v in "" "{M}-{D}-{YYYY}, {h}.{mm}.{ss}{ap}" "{YYYY}{MM}{DD}_{hh}{mm}{ss}" "{YYYY}/{MM}/{DD}/{hh}" "cam_{DD}.{MM}.{YYYY}-{hh}h{mm}m{ss}s" \
  "{*} [{YYYY}-{MM}-{DD}]" "{YYYY}-{MM}" "{MM}-{DD}" "{YYYY}-{MM}-{DD}-{Q}" "{YYYY}-{MM}-{DD}{" "{YYYY}-{MM}-{DD}\"" "{YYYY}-{MM}-{DD}\$(x)" \
  "{YYYY}-{MM}-{DD}${NL}" "{YYYY}-{MM}-{DD};x" "{YYYY}-{M}-{D}" "$(printf 'x%.0s' {1..110}){YYYY}{M}{D}"; do case_ timefmt "$v"; done
for v in "" "Front cameras" "Café Door (2)" "a\"b" 'a\\b' 'a`b' 'a$b' " lead" "trail " "a${NL}b" "a$(printf '\t')b" "$(printf 'x%.0s' {1..80})" "$(printf 'x%.0s' {1..81})" "$(printf 'é%.0s' {1..40})" "$(printf 'é%.0s' {1..41})" "x;y=z"; do case_ label "$v"; done
for v in 0 5 1234567 12345678 -1 "" " 5" "5${NL}" 1.5; do case_ int "$v"; done
echo "parity: $fails difference(s)"
[ "$fails" = 0 ]
