#!/usr/bin/env bash
# config/display/cosmic-display-monitor.sh - Wayland/COSMIC port of nvidia-capture-card's
# display-monitor.sh. Polls `cosmic-randr list`, debounces HDMI hotplug renegotiation when the
# streaming PC powers on/off, and re-runs cosmic-apply-layout automatically.
set -euo pipefail

RANDR="${COSMIC_RANDR:-cosmic-randr}"
APPLY_BIN="${COSMIC_APPLY_BIN:-$HOME/.local/bin/cosmic-apply-layout}"
POLL_INTERVAL="${POLL_INTERVAL:-3}"
DEBOUNCE_WAIT="${DEBOUNCE_WAIT:-10}"

log() { printf '%s [cosmic-display-monitor] %s\n' "$(date +'%F %T')" "$*"; }
get_state() {
  "$RANDR" list 2> /dev/null \
    | sed -E 's/\x1b\[[0-9;]*[[:alpha:]]//g' \
    | awk '/^[^[:space:]]/ { out=$1; print out, $2 } /Position:|Transform:|Mirror|current/ { print out, $0 }' \
    | LC_ALL=C sort \
    | sha256sum \
    | awk '{print $1}'
}

command -v "$RANDR" > /dev/null 2>&1 || { log "ERROR: $RANDR not found"; exit 1; }
[[ -x "$APPLY_BIN" ]] || { log "ERROR: $APPLY_BIN not executable"; exit 1; }

log "starting (poll=${POLL_INTERVAL}s, debounce=${DEBOUNCE_WAIT}s)"
"$APPLY_BIN" || log "WARNING: initial apply failed"
last_state="$(get_state)"

while true; do
  sleep "$POLL_INTERVAL"
  cur_state="$(get_state)"
  if [[ "$cur_state" != "$last_state" ]]; then
    log "display change detected; debouncing ${DEBOUNCE_WAIT}s..."
    while true; do
      sleep "$DEBOUNCE_WAIT"
      deb_state="$(get_state)"
      if [[ "$deb_state" == "$cur_state" ]]; then break; fi
      cur_state="$deb_state"
    done
    log "re-applying layout..."
    "$APPLY_BIN" || log "WARNING: layout apply failed"
    last_state="$(get_state)"
  fi
done
