#!/usr/bin/env bash
# Tests for audio_doctor.sh and audio_watchdog.sh.
#
# Every system command that reads audio state or makes sound (log, pmset, pgrep, ps, sysctl,
# afplay, ffmpeg) is replaced by a stub on PATH, and HOME and TMPDIR point into a temporary
# folder. The tests make no sound and do not touch your settings.
# shellcheck disable=SC2016  # stub bodies are single-quoted so they expand when the stub runs
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/audio_doctor.sh"
DOG="$ROOT/audio_watchdog.sh"
PASS=0; FAIL=0

WORK="$(mktemp -d "${TMPDIR:-/tmp}/audio-integrity-test.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
STUBS="$WORK/stubs"; PLAYED="$WORK/played"
mkdir -p "$STUBS" "$WORK/home" "$WORK/tmp"
export HOME="$WORK/home" TMPDIR="$WORK/tmp"
unset XDG_CONFIG_HOME AUDIO_INTEGRITY_CONFIG

_stub() { printf '#!/bin/bash\n%s\n' "$2" > "$STUBS/$1"; chmod +x "$STUBS/$1"; }
# The log stub prints the column header, then $STUB_EVENTS event lines.
_stub log '[ -z "${STUB_LOG_FAILS:-}" ] || exit 1
echo "Timestamp               Ty Process[PID:TID]"
i=0; while [ $i -lt "${STUB_EVENTS:-0}" ]; do
  echo "2030-01-01 12:00:00.000 Df exampleapp[100:1] skipping cycle due to overload"; i=$((i+1)); done'
_stub pmset 'i=0; while [ $i -lt "${STUB_CTX:-1}" ]; do
  echo "   pid 100(coreaudiod): PreventUserIdleSystemSleep named: \"example.context.preventuseridlesleep\""; i=$((i+1)); done'
_stub pgrep 'echo 100'
_stub ps 'echo "${STUB_ETIME:-02-00:00:00}"'
_stub sysctl 'case "$2" in vm.loadavg) echo "{ ${STUB_LOAD:-1.00} 1.00 1.00 }" ;; hw.logicalcpu) echo 8 ;; esac'
_stub afplay "echo \"\$1\" >> \"$PLAYED\"; exit \${STUB_AFPLAY_RC:-0}"
_stub ffmpeg 'case "$*" in
  *list_devices*) echo "[x] AVFoundation audio devices:"; echo "[x] [0] Example Loopback Device"; exit 1 ;;
  *) for a in "$@"; do case "$a" in *.wav) head -c "${STUB_BYTES:-20000}" /dev/zero > "$a" ;; esac; done ;;
esac'
export PATH="$STUBS:$PATH"

_ok()   { echo "[OK] $1"; PASS=$((PASS+1)); }
_fail() { echo "[FAIL] $1"; printf '%s\n' "${OUT:-}" | sed 's/^/        /'; FAIL=$((FAIL+1)); }

# _expect <name> <exit code> <substring or -> <command...>
_expect() {
  local name="$1" want_rc="$2" want="$3" rc
  shift 3
  OUT=$("$@" 2>&1); rc=$?
  if [ "$rc" -ne "$want_rc" ]; then _fail "$name: expected exit $want_rc, got $rc"; return; fi
  if [ "$want" != "-" ] && ! printf '%s' "$OUT" | grep -qF -- "$want"; then _fail "$name: output lacks '$want'"; return; fi
  _ok "$name"
}
_lacks() { if printf '%s' "$OUT" | grep -qF -- "$2"; then _fail "$1"; else _ok "$1"; fi; }

echo "== verdicts =="
C() { "$BASH" "$DOC" --classify "$@"; }
_expect "high dropout rate alerts"           1 "[ALERT]"        C 900 99999 1 1.0
_expect "middle dropout rate only warns"     0 "[WARN]"         C 30  99999 1 1.0
_expect "low dropout rate is silent"         0 -                C 2   99999 1 1.0
_lacks  "low dropout rate prints no finding" "cycles"
_expect "young coreaudiod alerts"            1 "respawned"      C 0 30 1 1.0
_expect "failed playback alerts"             1 "playback"       C 0 99999 0 1.0
_expect "unsampled playback is inconclusive" 3 "INCONCLUSIVE"   C 0 99999 - 1.0
_expect "unsampled dropouts are inconclusive" 3 "INCONCLUSIVE"  C - 99999 1 1.0
_expect "unsampled load is inconclusive"     3 "INCONCLUSIVE"   C 0 99999 1 -
_expect "unsampled contexts are inconclusive" 3 "INCONCLUSIVE"  C 0 99999 1 1.0 -
_expect "high load only warns"               0 "[WARN]"         C 0 99999 1 8.0
_expect "alert outranks unsampled"           1 "[ALERT]"        C 900 99999 - 1.0
_expect "many contexts alert"                1 "may be leaking" C 0 99999 1 1.0 128
_expect "some contexts warn"                 0 "[WARN]"         C 0 99999 1 1.0 25
_expect "few contexts are silent"            0 -                C 0 99999 1 1.0 2
_lacks  "few contexts print no finding"      "contexts"
_expect "a non-number is rejected"           2 "whole number"   C abc 99999 1 1.0
_expect "a bad playback value is rejected"   2 "playback_ok"    C 0 99999 yes 1.0
_expect "a bad load ratio is rejected"       2 "load_ratio"     C 0 99999 1 high
_expect "a bad context count is rejected"    2 "whole number"   C 0 99999 1 1.0 many

echo; echo "== process age parsing =="
_expect "mm:ss"       0 "138"    "$BASH" "$DOC" --etime-secs "02:18"
_expect "hh:mm:ss"    0 "5302"   "$BASH" "$DOC" --etime-secs "01:28:22"
_expect "dd-hh:mm:ss" 0 "810180" "$BASH" "$DOC" --etime-secs "09-09:03:00"

echo; echo "== live sampling, stubbed system =="
_expect "a quiet machine passes"              0 "dropouts/min=0 "   "$BASH" "$DOC"
_expect "events are counted, header is not"   0 "dropouts/min=30 "  env STUB_EVENTS=30 "$BASH" "$DOC"
_expect "rate is scaled to the window"        0 "dropouts/min=20 "  env STUB_EVENTS=10 "$BASH" "$DOC" --window 30
_expect "unreadable log is inconclusive"      3 "dropouts/min=- "   env STUB_LOG_FAILS=1 "$BASH" "$DOC"
_expect "failed player alerts"                1 "playback=0"        env STUB_AFPLAY_RC=1 "$BASH" "$DOC"
_expect "recent respawn alerts"               1 "respawned"         env STUB_ETIME=00:30 "$BASH" "$DOC"
_expect "contexts are counted"                1 "contexts=60"       env STUB_CTX=60 "$BASH" "$DOC"
_expect "load is divided by core count"       0 "load_per_core=5.0x" env STUB_LOAD=40.00 "$BASH" "$DOC"
_expect "no playback is inconclusive"         3 "--no-playback"     "$BASH" "$DOC" --no-playback
if [ -s "$HOME/.audio-integrity-af.log" ]; then _ok "a history line is written"; else _fail "no history log"; fi

echo; echo "== playback lock =="
LOCK="$TMPDIR/audio-integrity-af.playback.lock"
mkdir "$LOCK"; : > "$PLAYED"
_expect "a held lock is inconclusive" 3 "another probe" "$BASH" "$DOC"
if [ -s "$PLAYED" ]; then _fail "sound played while locked"; else _ok "nothing plays while locked"; fi
touch -t 202001010000 "$LOCK"
_expect "a stale lock is reclaimed" 0 "playback=1" "$BASH" "$DOC"
if [ -e "$LOCK" ]; then _fail "lock left behind"; else _ok "lock is released"; fi

echo; echo "== silence check =="
printf '#!/bin/sh\nexit 0\n' > "$WORK/allow"; printf '#!/bin/sh\nexit 3\n' > "$WORK/deny"
chmod +x "$WORK/allow" "$WORK/deny"; : > "$WORK/not-executable"
for case in allow:1:0 deny:0:3 not-executable:0:3 missing:0:3; do
  IFS=: read -r name plays want_rc <<EOF
$case
EOF
  echo "silence_check=$WORK/$name" > "$WORK/config"; : > "$PLAYED"
  _expect "silence check '$name' exit code" "$want_rc" - "$BASH" "$DOC" --config "$WORK/config"
  got=$(grep -c . "$PLAYED")
  if [ "$got" -eq "$plays" ]; then _ok "silence check '$name' played $got time(s)"
  else _fail "silence check '$name' played $got time(s), expected $plays"; fi
done

echo; echo "== capture =="
_expect "working capture device passes" 0 "delivered 20000 bytes" "$BASH" "$DOC" --capture-device "Example Loopback"
_expect "absent capture device alerts"  1 "was not found"         "$BASH" "$DOC" --capture-device "Nothing Here"
_expect "empty capture alerts"          1 "no audio data"         env STUB_BYTES=10 "$BASH" "$DOC" --capture-device "Example Loopback"

echo; echo "== config =="
mkdir -p "$HOME/.config/audio-integrity-af"
echo "dropout_alert=5" > "$HOME/.config/audio-integrity-af/config"
_expect "per-user config is read"          1 "alert at 5"     env STUB_EVENTS=8 "$BASH" "$DOC"
rm "$HOME/.config/audio-integrity-af/config"
_expect "the shipped example loads"        0 -                "$BASH" "$DOC" --config "$ROOT/config.example"
_expect "a missing named config is fatal"  2 "does not exist" "$BASH" "$DOC" --config "$WORK/absent"
echo "log_file=~/tilde.log" > "$WORK/config"
_expect "a leading ~/ is accepted"            0 -                "$BASH" "$DOC" --config "$WORK/config"
if [ -s "$HOME/tilde.log" ]; then _ok "tilde means the home folder"; else _fail "tilde was not expanded"; fi
echo "surprise=1" > "$WORK/config"
_expect "an unknown key is fatal"          2 "unknown key"    "$BASH" "$DOC" --config "$WORK/config"
echo 'window_s=$(touch pwned)' > "$WORK/config"
_expect "a command as a number is rejected" 2 "whole number"  "$BASH" "$DOC" --config "$WORK/config"
echo "capture_device=\$(touch $WORK/pwned)" > "$WORK/config"
_expect "a command as a name is only text" 1 "was not found"  "$BASH" "$DOC" --config "$WORK/config"
if [ -e "$WORK/pwned" ]; then _fail "a config value was executed"; else _ok "config values are not executed"; fi
_expect "an empty config name is rejected" 2 "needs a file"   "$BASH" "$DOC" --config ""
_expect "quiet prints nothing"             0 -                "$BASH" "$DOC" --quiet
if [ -z "$OUT" ]; then _ok "quiet output is empty"; else _fail "--quiet printed output"; fi
_expect "a zero window is rejected"        2 "at least 1"     "$BASH" "$DOC" --window 0
_expect "an unknown argument is rejected"  2 "unknown argument" "$BASH" "$DOC" --bogus

echo; echo "== watchdog =="
# A fake clock that advances 30s per reading, so a one-minute window ends at once.
_stub date 'if [ "$1" = "+%s" ]; then n=$(cat "$TMPDIR/clock" 2>/dev/null || echo 1000); echo $((n+30)) > "$TMPDIR/clock"; echo "$n"; else /bin/date "$@"; fi'
_stub sleep 'exit 0'
_expect "clean window passes"          0 "[OK]"             "$BASH" "$DOG" --minutes 1
_expect "degraded window fails"        1 "worst_dropouts_per_min=900" env STUB_EVENTS=900 "$BASH" "$DOG" --minutes 1
_expect "unsampled window is inconclusive" 3 "[INCONCLUSIVE]" env STUB_LOG_FAILS=1 "$BASH" "$DOG" --minutes 1
_expect "bad config stops the watch"   2 "does not exist"   "$BASH" "$DOG" --minutes 1 --config "$WORK/absent"
_expect "bad minutes are rejected"     2 "whole number"     "$BASH" "$DOG" --minutes soon
_expect "an empty log name is rejected" 2 "needs a value"   "$BASH" "$DOG" --minutes 1 --log ""
_expect "the watchdog writes its log"  0 "[OK]"             "$BASH" "$DOG" --minutes 1 --log "$WORK/watch.log"
if grep -qF "sample=1 OK" "$WORK/watch.log"; then _ok "the sample is in the log"; else _fail "no sample in the watchdog log"; fi

echo
echo "passed=$PASS failed=$FAIL"
[ "$FAIL" -eq 0 ]
