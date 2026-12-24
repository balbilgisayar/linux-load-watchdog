# shellcheck shell=bash
# Alert state: a key=value file, replaced atomically and guarded by a lock.

state_reset() {
  S_LEVEL=ok           # level seen by the previous check
  S_SINCE=0            # start of the current (or last) incident
  S_ENDED=0            # end of the last incident
  S_PEAK=0             # highest load during the incident
  S_EMAIL_WARNING_AT=0 # last successful delivery, per tier and channel
  S_EMAIL_CRITICAL_AT=0
  S_SMS_AT=0
  S_EMAIL_NOTIFIED=0 # 1 while a recovery message is owed on the channel
  S_SMS_NOTIFIED=0
}

state_serialize() {
  local name
  for name in S_LEVEL S_SINCE S_ENDED S_PEAK S_EMAIL_WARNING_AT S_EMAIL_CRITICAL_AT \
    S_SMS_AT S_EMAIL_NOTIFIED S_SMS_NOTIFIED; do
    printf '%s=%s\n' "$name" "${!name}"
  done
}

state_valid() {
  case "$1" in
    S_LEVEL) [[ "$2" =~ ^(ok|warning|critical)$ ]] ;;
    S_PEAK) is_load "$2" ;;
    S_EMAIL_NOTIFIED | S_SMS_NOTIFIED) [[ "$2" =~ ^[01]$ ]] ;;
    S_SINCE | S_ENDED | S_EMAIL_WARNING_AT | S_EMAIL_CRITICAL_AT | S_SMS_AT)
      [[ "$2" =~ ^(0|[1-9][0-9]{0,11})$ ]]
      ;;
    *) false ;;
  esac
}

state_load() {
  local file="$STATE_DIR/state" key value
  state_reset
  if [[ ! -e "$file" ]]; then
    # A directory we may not enter looks the same as a missing file.
    [[ ! -d "$STATE_DIR" || -x "$STATE_DIR" ]]
    return
  fi
  if [[ ! -r "$file" ]]; then
    log error "cannot read state file: $file"
    return 1
  fi
  while IFS='=' read -r key value; do
    if ! state_valid "$key" "$value"; then
      log warn "state file is corrupt; starting from a clean state: $file"
      state_reset
      return 0
    fi
    printf -v "$key" '%s' "$value"
  done <"$file"
}

state_save() {
  local tmp
  if tmp="$(mktemp "$STATE_DIR/.state.XXXXXX")"; then
    if state_serialize >"$tmp" && mv -f "$tmp" "$STATE_DIR/state"; then
      return 0
    fi
    rm -f "${tmp:?}"
  fi
  log error "cannot write state in $STATE_DIR; alerts are withheld because cooldowns would not work"
  return 1
}

# Returns 0 when locked, 2 when another instance holds the lock, 1 on error.
# The lock lives on file descriptor 9 until the process exits.
state_lock() {
  require_command flock || return 1
  if ! mkdir -p "$STATE_DIR" || [[ ! -w "$STATE_DIR" ]]; then
    log error "state directory is not writable: $STATE_DIR"
    return 1
  fi
  exec 9>"$STATE_DIR/lock" || return 1
  flock -n 9 || return 2
}

# cooldown_over NOW LAST MINUTES. A LAST in the future means the clock was
# stepped back; treat the cooldown as over rather than muting alerts.
cooldown_over() {
  (($2 == 0 || $2 > $1 || $1 - $2 >= $3 * 60))
}
