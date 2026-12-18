# Shared helpers for Redcar trigger plugins. Source this file; do not run it.
#
# The core idea: each poll produces the *current* set of items in the watched
# state (e.g. "PRs awaiting my review"). We compare it with the set saved on the
# previous poll and emit an event only for items that just entered the set.
# On the very first poll there is no saved set, so we save a baseline and emit
# nothing: items already in that state when the plugin starts are not "new".

set -euo pipefail

redcar_log() { printf '[%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

redcar_state_dir() {
  local d="${REDCAR_STATE_DIR:-}"
  if [[ -z "$d" ]]; then
    redcar_log "REDCAR_STATE_DIR is not set"
    exit 2
  fi
  mkdir -p "$d"
  printf '%s' "$d"
}

# redcar_emit_new_transitions <state-file> <current-items-json>
#
# current-items-json is a JSON array of objects, each with:
#   key   - stable identity of the item (e.g. "owner/repo#12"); used for the set diff
#   event - the Redcar event object to print if the item is new
# Prints one event per line for keys not present in the previous set, then
# atomically saves the current key set. Exits without printing on first run.
redcar_emit_new_transitions() {
  local state_file="$1" current="$2"
  local current_keys
  current_keys="$(jq -c '[.[].key] | unique' <<<"$current")"

  if [[ ! -f "$state_file" ]]; then
    redcar_log "first poll: recording baseline of $(jq length <<<"$current_keys") item(s), emitting nothing"
  else
    jq -c --slurpfile prev "$state_file" \
      '.[] | select(.key as $k | ($prev[0].keys | index($k)) | not) | .event' <<<"$current"
  fi

  local tmp
  tmp="$(mktemp "${state_file}.XXXXXX")"
  jq -n --argjson keys "$current_keys" \
    '{version: 1, updatedAt: (now | todate), keys: $keys}' >"$tmp"
  mv "$tmp" "$state_file"
}

redcar_require() {
  local name="$1" var="REDCAR_CONFIG_$1"
  if [[ -z "${!var:-}" ]]; then
    redcar_log "missing required config: $(tr "[:upper:]" "[:lower:]" <<<"$name") (env $var)"
    exit 2
  fi
}
