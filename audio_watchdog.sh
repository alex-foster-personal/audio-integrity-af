#!/usr/bin/env bash
# audio_watchdog.sh - run audio_doctor.sh repeatedly for a while and report one verdict.
# A single clean check only proves that instant; intermittent faults need a window.
#
# USAGE:
#   audio_watchdog.sh [--minutes 20] [--interval 60] [--config FILE] [--log FILE]
#
# EXIT: 0 = every sample clean. 1 = at least one ALERT. 3 = INCONCLUSIVE (a sample could not be
# taken). 2 = bad arguments or config.
set -uo pipefail

MINUTES=20; INTERVAL=60; OUT=""; CONFIG=""
DOC="$(cd "$(dirname "$0")" && pwd)/audio_doctor.sh"

_die() { echo "[ERROR] audio_watchdog.sh: $1" >&2; exit 2; }
_positive() { case "$2" in ''|*[!0-9]*) _die "$1 needs a whole number above 0" ;; esac; [ "$((10#$2))" -gt 0 ] || _die "$1 needs a whole number above 0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --minutes|--interval|--config|--log) [ $# -ge 2 ] || _die "$1 needs a value" ;;
    *) _die "unknown argument '$1'" ;;
  esac
  [ -n "$2" ] || _die "$1 needs a value"
  case "$1" in
    --minutes)  _positive "$1" "$2"; MINUTES=$((10#$2)) ;;
    --interval) _positive "$1" "$2"; INTERVAL=$((10#$2)) ;;
    --config)   CONFIG="$2" ;;
    --log)      OUT="$2" ;;
  esac
  shift 2
done
[ -f "$DOC" ] || _die "$DOC is missing"

DEADLINE=$(( $(date +%s) + MINUTES * 60 ))
N=0; ALERTS=0; INCONC=0; WORST_DPM=0

echo "audio_watchdog: ${MINUTES}m window, sampling every ${INTERVAL}s"
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  # --no-capture: opening an input device every minute would disturb whatever is using it.
  if [ -n "$CONFIG" ]; then
    REPORT=$("$BASH" "$DOC" --config "$CONFIG" --no-capture 2>&1); RC=$?
  else
    REPORT=$("$BASH" "$DOC" --no-capture 2>&1); RC=$?
  fi
  if [ "$RC" -eq 2 ]; then printf '%s\n' "$REPORT" >&2; exit 2; fi
  N=$((N+1))
  DPM=$(printf '%s\n' "$REPORT" | sed -n 's/.*dropouts\/min=\([0-9-]*\).*/\1/p')
  case "$RC" in
    0) STATUS=OK ;;
    1) STATUS=ALERT; ALERTS=$((ALERTS+1)) ;;
    *) STATUS=INCONCLUSIVE; INCONC=$((INCONC+1)) ;;
  esac
  [ -n "$DPM" ] && [ "$DPM" != "-" ] && [ "$DPM" -gt "$WORST_DPM" ] && WORST_DPM="$DPM"
  MSG="$(date '+%H:%M:%S') sample=$N $STATUS dropouts/min=${DPM:--}"
  echo "$MSG"
  if [ -n "$OUT" ]; then echo "$MSG" >> "$OUT" || _die "cannot write '$OUT'"; fi
  REMAINING=$(( DEADLINE - $(date +%s) ))
  [ "$REMAINING" -gt 0 ] || break
  if [ "$REMAINING" -lt "$INTERVAL" ]; then sleep "$REMAINING"; else sleep "$INTERVAL"; fi
done

echo "---"
echo "samples=$N alerts=$ALERTS inconclusive=$INCONC worst_dropouts_per_min=$WORST_DPM"
if [ "$ALERTS" -gt 0 ]; then
  echo "[FAIL] audio was degraded during the window."; exit 1
elif [ "$N" -eq 0 ] || [ "$INCONC" -gt 0 ]; then
  echo "[INCONCLUSIVE] a sample could not be taken; this window proves nothing."; exit 3
fi
echo "[OK] every sample in the ${MINUTES}m window was clean (worst ${WORST_DPM} dropouts/min)."
