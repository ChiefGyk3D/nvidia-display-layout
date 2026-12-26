#!/usr/bin/env bash
# config/display/cosmic-apply-layout.sh - Wayland/COSMIC replacement for nvidia-capture-card's
# apply-layout.sh. Positions all three desktop monitors whether or not the streaming PC capture
# card output (HDMI-A-1) is connected, and mirrors the center monitor to the capture card when
# it IS connected (then ensures the PipeWire combined audio sink picks up NVIDIA HDMI audio).
#
# Usage: cosmic-apply-layout [--dry-run] [--layout FILE]
set -euo pipefail

LAYOUT_FILE="${LAYOUT_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/cosmic-display-layout.env}"
RANDR="${COSMIC_RANDR:-cosmic-randr}"
ENSURE_AUDIO="${PIPEWIRE_ENSURE_BIN:-$HOME/.local/bin/pipewire-ensure-defaults}"
NVIDIA_AUDIO_CARD="${NVIDIA_AUDIO_CARD:-}"
HDMI_PROFILE="${HDMI_PROFILE:-}"
DRY_RUN=0

while (($#)); do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --layout) LAYOUT_FILE="${2:?--layout needs a file}"; shift ;;
    -h | --help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: $0 [--dry-run] [--layout FILE]" >&2; exit 64 ;;
  esac
  shift
done

have() { command -v "$1" > /dev/null 2>&1; }
log() { printf '%s [cosmic-layout] %s\n' "$(date +'%F %T')" "$*"; }
run_cmd() {
  if ((DRY_RUN)); then
    printf '[dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

have "$RANDR" || { echo "cosmic-randr not found ($RANDR)" >&2; exit 1; }
[[ -r "$LAYOUT_FILE" ]] || { echo "layout file not readable: $LAYOUT_FILE" >&2; exit 1; }

declare -A L=()
while IFS='=' read -r k v || [[ -n "$k" ]]; do
  [[ "$k" =~ ^[A-Z_]+$ && "$v" =~ ^[A-Za-z0-9._:,\|\ -]*$ ]] && L[$k]="$v"
done < <(grep -Ev '^[[:space:]]*(#|$)' "$LAYOUT_FILE")

LIST="$("$RANDR" list 2> /dev/null | sed -E 's/\x1b\[[0-9;]*[[:alpha:]]//g' || true)"
has_output() { awk -v c="$1" '/^[^[:space:]]/ && $1 == c { f=1 } END { exit f ? 0 : 1 }' <<< "$LIST"; }

# 1. Always orient the three main monitors regardless of capture card state.
for p in LEFT CENTER RIGHT; do
  conn="${L[${p}_CONN]:-}"
  mode="${L[${p}_MODE]:-}"
  hz="${L[${p}_HZ]:-}"
  pos="${L[${p}_POS]:-}"
  tr="${L[${p}_TRANSFORM]:-}"
  [[ -n "$conn" && -n "$mode" && -n "$hz" && -n "$pos" ]] || continue
  if ! has_output "$conn"; then
    log "output $p ($conn) not connected; skipping"
    continue
  fi
  args=(mode "$conn" "${mode%x*}" "${mode#*x}" --refresh "$hz" --pos-x "${pos%,*}" --pos-y "${pos#*,}")
  if [[ -n "$tr" ]]; then args+=(--transform "$tr"); fi
  log "applying $p ($conn): ${mode}@${hz} at ${pos}${tr:+ transform=$tr}"
  run_cmd "$RANDR" "${args[@]}" || log "WARNING: cosmic-randr failed for $conn"
done

# 2. Mirror center monitor to capture card ONLY when the capture output is present.
cap="${L[CAPTURE_CONN]:-${L[CAPTURE_OUT]:-}}"
main="${L[MAIN_OUT]:-${L[CENTER_CONN]:-}}"
cmode="${L[CAPTURE_MODE]:-2560x1440}"
chz="${L[CAPTURE_HZ]:-60}"
act="${L[ACTION]:-mirror}"

detect_hdmi_card_and_profile() {
  local want_card="$1" model_re="$2"
  pactl list cards 2> /dev/null | awk -v want_card="$want_card" -v re="$model_re" '
    BEGIN { cur_card = ""; card_ok = 0; in_ports = 0; matched = 0; re_lc = tolower(re); want_lc = tolower(want_card) }
    /^Card #[0-9]+/ { cur_card = ""; card_ok = 0; in_ports = 0; matched = 0; next }
    /^[[:space:]]*Name:[[:space:]]*/ {
      val = $0; sub(/^[[:space:]]*Name:[[:space:]]*/, "", val)
      cur_card = val
      card_ok = (want_lc == "" || tolower(val) == want_lc)
      next
    }
    !card_ok { next }
    /^[[:space:]]*Ports:/ { in_ports = 1; next }
    !in_ports { next }
    /^\t\t[^[:space:]]/ { matched = 0 }
    /device\.product\.name[[:space:]]*=/ {
      if (tolower($0) ~ re_lc) matched = 1
    }
    matched && /Part of profile\(s\):/ {
      line = $0; sub(/.*Part of profile\(s\):[[:space:]]*/, "", line)
      n = split(line, arr, /,[[:space:]]*/)
      for (i = 1; i <= n; i++) {
        if (arr[i] ~ /^output:hdmi-stereo/) { print cur_card "\t" arr[i]; exit 0 }
      }
      if (n >= 1 && arr[1] != "") { print cur_card "\t" arr[1]; exit 0 }
    }
  '
}

if [[ -n "$cap" ]] && has_output "$cap"; then
  log "capture output $cap detected (action=$act, source=$main)"
  run_cmd "$RANDR" mode "$cap" "${cmode%x*}" "${cmode#*x}" --refresh "$chz" --scale 1 || log "WARNING: capture mode set failed for $cap"
  if [[ "$act" == mirror && -n "$main" ]] && has_output "$main"; then
    run_cmd "$RANDR" mirror "$cap" "$main" || log "WARNING: mirror $cap -> $main failed"
  elif [[ "$act" == disable ]]; then
    run_cmd "$RANDR" disable "$cap" || log "WARNING: disable $cap failed"
  fi
  if ((DRY_RUN == 0)); then
    sleep 2
    if have pactl; then
      card="${NVIDIA_AUDIO_CARD:-${L[NVIDIA_AUDIO_CARD]:-}}"
      prof="${HDMI_PROFILE:-${L[HDMI_PROFILE]:-}}"
      if [[ -z "$prof" || -z "$card" ]]; then
        detected="$(detect_hdmi_card_and_profile "$card" "${L[CAPTURE_MODEL]:-Elgato|4K Pro}" || true)"
        if [[ -n "$detected" ]]; then
          det_card="${detected%%$'\t'*}"
          det_prof="${detected#*$'\t'}"
          card="${card:-$det_card}"
          prof="${prof:-$det_prof}"
        fi
      fi
      if [[ -n "$card" && -n "$prof" ]]; then
        log "setting audio profile on $card: $prof"
        pactl set-card-profile "$card" "$prof" 2> /dev/null || true
      else
        log "WARNING: could not auto-detect HDMI audio card/profile for CAPTURE_MODEL=${L[CAPTURE_MODEL]:-Elgato|4K Pro}; set NVIDIA_AUDIO_CARD and HDMI_PROFILE explicitly if needed"
      fi
    fi
    if [[ -x "$ENSURE_AUDIO" ]]; then
      "$ENSURE_AUDIO" || log "WARNING: $ENSURE_AUDIO returned non-zero"
    fi
  fi
else
  log "capture output ${cap:-unset} not connected; 3-monitor base layout applied (PipeWire combined_out stays on RODECaster)"
fi
