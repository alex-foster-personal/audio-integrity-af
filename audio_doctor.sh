#!/usr/bin/env bash
# audio_doctor.sh - one-shot health check for a Mac's CoreAudio stack.
#
# USAGE:
#   audio_doctor.sh [--config FILE] [--window SECONDS] [--capture-device NAME]
#                   [--no-capture] [--no-playback] [--quiet]
#   audio_doctor.sh --classify <dropouts_per_min> <coreaudiod_age_s> <playback_ok> <load_ratio> [contexts]
#   audio_doctor.sh --etime-secs <[[dd-]hh:]mm:ss>
#
# EXIT: 0 = no alert and every signal sampled. 1 = ALERT. 3 = INCONCLUSIVE (a signal could not be
# sampled). 2 = bad arguments or config. An unsampled signal is never counted as a pass.
#
# Written for bash 3.2, the version macOS ships.
set -uo pipefail

PHRASE="skipping cycle due to overload"

# Defaults. A config file can change any of these; see config.example.
window_s=60
dropout_warn=10
dropout_alert=60
restart_alert_s=600
context_warn=20
context_alert=50
load_warn=4
capture_device=""
sound_file=/System/Library/Sounds/Pop.aiff
log_file="$HOME/.audio-integrity-af.log"
silence_check=""

_die() { echo "[ERROR] audio_doctor.sh: $1" >&2; exit 2; }
_is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }
_trim() { local s="$1"; s="${s#"${s%%[![:space:]]*}"}"; printf '%s' "${s%"${s##*[![:space:]]}"}"; }

# The config file is parsed, never sourced. The only thing in it that runs is the program named
# by silence_check.
_load_config() {
  local file="$1" line key value n=0
  [ -f "$file" ] && [ -r "$file" ] || _die "config file '$file' does not exist or cannot be read"
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    line=$(_trim "$line")
    case "$line" in ''|'#'*) continue ;; esac
    case "$line" in *=*) : ;; *) _die "$file line $n: expected key=value" ;; esac
    key=$(_trim "${line%%=*}")
    value=$(_trim "${line#*=}")
    # shellcheck disable=SC2088  # matching a literal "~/" is the point
    case "$value" in "~/"*) value="$HOME/${value#??}" ;; esac
    case "$key" in
      window_s|dropout_warn|dropout_alert|restart_alert_s|context_warn|context_alert|load_warn)
        _is_uint "$value" || _die "$file line $n: $key must be a whole number"
        printf -v "$key" '%s' "$((10#$value))" ;;
      capture_device|silence_check)
        printf -v "$key" '%s' "$value" ;;
      sound_file|log_file)
        [ -n "$value" ] || _die "$file line $n: $key must not be empty"
        printf -v "$key" '%s' "$value" ;;
      *) _die "$file line $n: unknown key '$key'" ;;
    esac
  done < "$file"
}

config=""; cli_window=""; cli_capture=""; cli_capture_set=0
DO_PLAYBACK=1; QUIET=0; MODE=check
while [ $# -gt 0 ]; do
  case "$1" in
    --config)         [ $# -ge 2 ] && [ -n "$2" ] || _die "--config needs a file"; config="$2"; shift 2 ;;
    --window)         [ $# -ge 2 ] || _die "--window needs a number of seconds"; cli_window="$2"; shift 2 ;;
    --capture-device) [ $# -ge 2 ] || _die "--capture-device needs a name"; cli_capture="$2"; cli_capture_set=1; shift 2 ;;
    --no-capture)     cli_capture=""; cli_capture_set=1; shift ;;
    --no-playback)    DO_PLAYBACK=0; shift ;;
    --quiet)          QUIET=1; shift ;;
    --classify)       MODE=classify; shift; break ;;
    --etime-secs)     MODE=etime; shift; break ;;
    *) _die "unknown argument '$1'" ;;
  esac
done

# A file named by --config or AUDIO_INTEGRITY_CONFIG must exist. The per-user file is optional.
config="${config:-${AUDIO_INTEGRITY_CONFIG:-}}"
default_config="${XDG_CONFIG_HOME:-$HOME/.config}/audio-integrity-af/config"
if [ -n "$config" ]; then _load_config "$config"
elif [ -e "$default_config" ]; then _load_config "$default_config"
fi
if [ -n "$cli_window" ]; then
  _is_uint "$cli_window" || _die "--window must be a whole number of seconds"
  window_s=$((10#$cli_window))
fi
[ "$window_s" -gt 0 ] || _die "the window must be at least 1 second"
[ "$cli_capture_set" -eq 0 ] || capture_device="$cli_capture"

FINDINGS=()   # "ALERT|..." or "WARN|..."
UNSAMPLED=()
_add() { FINDINGS+=("$1|$2"); }

# Every threshold decision lives here, so the tests exercise the same code as a live check.
# $1 dropouts/min  $2 coreaudiod age in seconds  $3 playback (1|0|-)  $4 load per core  [$5 contexts]
# "-" means the signal could not be sampled.
_classify() {
  local dpm="$1" age="$2" play="$3" loadr="$4" ctx="${5:-}"

  if [ "$dpm" = "-" ]; then
    UNSAMPLED+=("dropouts: the unified log could not be read")
  elif [ "$dpm" -ge "$dropout_alert" ]; then
    _add ALERT "CoreAudio is dropping $dpm IO cycles/min (alert at $dropout_alert). Sound is likely to stutter, ring or garble."
  elif [ "$dpm" -ge "$dropout_warn" ]; then
    _add WARN "CoreAudio is dropping $dpm IO cycles/min (warn at $dropout_warn)."
  fi

  if [ "$age" = "-" ]; then
    UNSAMPLED+=("coreaudiod: process age could not be read")
  elif [ "$age" -lt "$restart_alert_s" ]; then
    _add ALERT "coreaudiod respawned or started ${age}s ago. Audio streams opened before then were dropped; apps may need to reconnect."
  fi

  case "$play" in
    1) : ;;
    0) _add ALERT "playback to the default output FAILED." ;;
    *) UNSAMPLED+=("playback: ${PLAY_REASON:-not sampled}") ;;
  esac

  if [ "$loadr" = "-" ]; then
    UNSAMPLED+=("load: could not be read")
  elif [ "${loadr%%.*}" -ge "$load_warn" ]; then
    _add WARN "1-minute load is ${loadr}x the core count (warn at ${load_warn}x). Busy machines can starve audio threads."
  fi

  if [ "$ctx" = "-" ]; then
    UNSAMPLED+=("contexts: power assertions could not be read")
  elif [ -n "$ctx" ] && [ "$ctx" -ge "$context_alert" ]; then
    _add ALERT "coreaudiod holds $ctx output contexts (alert at $context_alert). They may be leaking. Restarting it while nothing plays clears them: sudo killall coreaudiod"
  elif [ -n "$ctx" ] && [ "$ctx" -ge "$context_warn" ]; then
    _add WARN "coreaudiod holds $ctx output contexts (warn at $context_warn)."
  fi
}

# macOS ps has no `etimes` keyword, so the age comes from the `etime` text, [[dd-]hh:]mm:ss.
_etime_to_secs() {
  awk -v t="$1" 'BEGIN{
    d=0; if (split(t,p,"-")==2) { d=p[1]; t=p[2] }
    n=split(t,c,":")
    if      (n==3) s=c[1]*3600+c[2]*60+c[3]
    else if (n==2) s=c[1]*60+c[2]
    else           s=c[1]
    printf "%d", d*86400+s
  }'
}

_print_findings() {   # $1 = line prefix
  local f u
  for f in "${FINDINGS[@]:-}"; do [ -n "$f" ] && echo "$1[${f%%|*}] ${f#*|}"; done
  for u in "${UNSAMPLED[@]:-}"; do [ -n "$u" ] && echo "$1[INCONCLUSIVE] $u"; done
}

_verdict() {   # an ALERT outranks an unsampled signal
  local f
  for f in "${FINDINGS[@]:-}"; do case "$f" in ALERT\|*) return 1 ;; esac; done
  [ "${#UNSAMPLED[@]}" -gt 0 ] && return 3
  return 0
}

PLAY_REASON=""

if [ "$MODE" = etime ]; then
  [ $# -eq 1 ] || _die "--etime-secs needs one '[[dd-]hh:]mm:ss' argument"
  _etime_to_secs "$1"; echo; exit 0
fi

if [ "$MODE" = classify ]; then
  [ $# -eq 4 ] || [ $# -eq 5 ] || _die "--classify needs 4 or 5 arguments: dropouts_per_min coreaudiod_age_s playback_ok load_ratio [contexts]"
  # `[ -ge ]` only complains about a non-number, which would end in a false pass.
  for v in "$1" "$2" "${5:--}"; do
    [ "$v" = "-" ] || _is_uint "$v" || _die "--classify: '$v' must be a whole number or -"
  done
  case "$3" in 1|0|-) : ;; *) _die "--classify: playback_ok must be 1, 0 or -" ;; esac
  number='^[0-9]+([.][0-9]+)?$'
  [ "$4" = "-" ] || [[ "$4" =~ $number ]] || _die "--classify: load_ratio must be a number or -"
  _classify "$@"
  _print_findings ""
  _verdict; exit $?
fi

#----- live sampling. Each function sets one global. -------------------------------------------
_sample_dropouts() {
  local raw n
  DPM="-"
  # `log show` records its own command line, which contains the phrase, so exclude `log` itself.
  raw=$(log show --last "${window_s}s" --info --debug --style compact \
        --predicate "eventMessage CONTAINS \"$PHRASE\" AND process != \"log\"" 2>/dev/null) || return
  # Only lines that start with a date are events; the column header is not.
  n=$(printf '%s\n' "$raw" | grep -c "^[0-9].*$PHRASE")
  DPM=$((n * 60 / window_s))
}

_sample_coreaudiod_age() {
  local pid et
  AGE="-"
  pid=$(pgrep -x coreaudiod | head -1)
  [ -n "$pid" ] || return
  et=$(ps -p "$pid" -o etime= 2>/dev/null | tr -d ' ')
  [ -n "$et" ] || return
  AGE=$(_etime_to_secs "$et")
}

# One probe at a time: two copies starting and stopping the output together can make a healthy
# machine report a failed playback. mkdir is atomic; a lock older than 60s is treated as stale.
LOCK_DIR="${TMPDIR:-/tmp}/audio-integrity-af.playback.lock"

_sample_playback() {
  local now then_s
  PLAY="-"
  if [ "$DO_PLAYBACK" -ne 1 ]; then PLAY_REASON="turned off with --no-playback"; return; fi
  if [ -n "$silence_check" ] && ! "$silence_check" >/dev/null 2>&1; then
    PLAY_REASON="no sound played, silence_check did not exit 0"; return
  fi
  if [ ! -r "$sound_file" ]; then PLAY_REASON="sound file '$sound_file' cannot be read"; return; fi

  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    now=$(date +%s)
    then_s=$(/usr/bin/stat -f %m "$LOCK_DIR" 2>/dev/null) || then_s=$now
    if [ $((now - then_s)) -le 60 ] || ! { rmdir "$LOCK_DIR" && mkdir "$LOCK_DIR"; } 2>/dev/null; then
      PLAY_REASON="could not take the lock $LOCK_DIR (another probe may be running)"; return
    fi
  fi
  trap 'rmdir "$LOCK_DIR" 2>/dev/null' EXIT
  if afplay "$sound_file" >/dev/null 2>&1; then PLAY=1; else PLAY=0; fi
  rmdir "$LOCK_DIR" 2>/dev/null; trap - EXIT
}

_sample_load_ratio() {
  local one cores
  LOADR="-"
  one=$(LC_ALL=C sysctl -n vm.loadavg 2>/dev/null | awk '{print $2}')
  cores=$(sysctl -n hw.logicalcpu 2>/dev/null)
  [ -n "$one" ] && [ -n "$cores" ] || return
  LOADR=$(LC_ALL=C awk -v l="$one" -v c="$cores" 'BEGIN{printf "%.1f", l/c}')
}

# Each open output context shows up as a coreaudiod sleep-prevention assertion, so counting them
# is a way to spot contexts that are never released, without needing root.
_sample_contexts() {
  local out
  CTX="-"
  out=$(pmset -g assertions 2>/dev/null) || return
  CTX=$(printf '%s\n' "$out" | grep -c 'coreaudiod).*preventuseridlesleep')
}

_check_capture() {
  local idx dir bytes
  [ -n "$capture_device" ] || return 0
  if ! command -v ffmpeg >/dev/null 2>&1; then
    UNSAMPLED+=("capture: ffmpeg is not installed, '$capture_device' not checked"); return 0
  fi
  idx=$(ffmpeg -hide_banner -f avfoundation -list_devices true -i "" 2>&1 \
        | awk -v d="$capture_device" '/AVFoundation audio devices/{a=1; next} a && index($0,d){ if (match($0,/\[[0-9]+\] /)) { print substr($0,RSTART+1,RLENGTH-3); exit } }')
  if [ -z "$idx" ]; then
    _add ALERT "capture device '$capture_device' was not found by ffmpeg."
    return 0
  fi
  if ! dir=$(mktemp -d "${TMPDIR:-/tmp}/audio-integrity-af.XXXXXX"); then
    UNSAMPLED+=("capture: no temporary directory"); return 0
  fi
  if ffmpeg -hide_banner -loglevel error -f avfoundation -i ":$idx" -t 1 -ac 2 -ar 48000 "$dir/capture.wav" -y >/dev/null 2>&1 \
     && [ -s "$dir/capture.wav" ] && bytes=$(/usr/bin/stat -f %z "$dir/capture.wav") && [ "$bytes" -gt 10000 ]; then
    CAPTURE_NOTE="'$capture_device' (index $idx) opened and delivered $bytes bytes in 1s"
  else
    _add ALERT "capture device '$capture_device' (index $idx) is present but delivered no audio data."
  fi
  rm -f "$dir/capture.wav"; rmdir "$dir"
}

_sample_dropouts
_sample_contexts
_sample_coreaudiod_age
_sample_playback
_sample_load_ratio
CAPTURE_NOTE=""
_check_capture
_classify "$DPM" "$AGE" "$PLAY" "$LOADR" "$CTX"
_verdict; RC=$?

if [ "$QUIET" -eq 0 ]; then
  echo "audio_doctor $(date '+%a %d %b %Y %H:%M:%S %Z')"
  echo "  dropouts/min=$DPM  coreaudiod_age=${AGE}s  playback=$PLAY  load_per_core=${LOADR}x  contexts=$CTX"
  [ -n "$CAPTURE_NOTE" ] && echo "  capture: $CAPTURE_NOTE"
  _print_findings "  "
  case "$RC" in
    0) echo "  [OK] no alert, and every requested signal was sampled." ;;
    1) echo "  [FAIL] audio is degraded or was just reset." ;;
    3) echo "  [INCONCLUSIVE] a signal could not be sampled; this is not a pass." ;;
  esac
fi

# The unified log rolls over, so keep one line per run as a history.
if ! { printf '%s rc=%s dropouts_per_min=%s coreaudiod_age_s=%s playback=%s load_per_core=%s contexts=%s findings=%s\n' \
  "$(date '+%Y-%m-%d %H:%M:%S %Z')" "$RC" "$DPM" "$AGE" "$PLAY" "$LOADR" "$CTX" \
  "$(printf '%s;' "${FINDINGS[@]:-}")" >> "$log_file"; } 2>/dev/null; then
  echo "[WARN] audio_doctor.sh: could not write the history log '$log_file'" >&2
fi

exit "$RC"
