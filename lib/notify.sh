# shellcheck shell=bash
# Channel setup, message composition and alert routing.
#
# Adapter contract - lib/adapters/<email|sms>/<name>.sh must define:
#   <kind>_<name>_validate              log and return 1 if settings are invalid
#   email_<name>_send EVENT SUBJECT BODY
#   sms_<name>_send   EVENT MESSAGE
# EVENT is warning, critical, recovery or test. A send returns 0 only when the
# message was accepted.

readonly SMS_MAX_LENGTH=160

# load_channel KIND NAME - load the adapter and set CHANNEL_STATUS.
load_channel() {
  local kind="$1" name="$2" file="$ROOT_DIR/lib/adapters/$1/$2.sh"
  CHANNEL_STATUS=disabled
  [[ "$name" != none ]] || return 0
  CHANNEL_STATUS=invalid
  if [[ ! "$name" =~ ^[a-z0-9_]+$ || ! -f "$file" ]]; then
    log error "unknown $kind adapter '$name'"
    return 0
  fi
  # shellcheck disable=SC1090 # path is validated above
  source "$file"
  if "${kind}_${name}_validate"; then
    CHANNEL_STATUS=ready
  else
    log error "$kind adapter '$name' is misconfigured; nothing will be sent through it"
  fi
}

# One broken channel must not silence the other, so problems are recorded here
# and reported through the exit status instead of aborting.
channels_init() {
  load_channel email "$EMAIL_CHANNEL"
  EMAIL_STATUS="$CHANNEL_STATUS"
  load_channel sms "$SMS_PROVIDER"
  SMS_STATUS="$CHANNEL_STATUS"
  if [[ "$EMAIL_STATUS" == disabled && "$SMS_STATUS" == disabled ]]; then
    log warn "no alert channel is enabled; set EMAIL_CHANNEL and/or SMS_PROVIDER"
  fi
}

validate_sms_recipients() {
  local number
  require_vars SMS_TO || return 1
  split_list "$SMS_TO"
  for number in "${LIST[@]}"; do
    [[ "$number" =~ ^\+?[0-9]{5,15}$ ]] || {
      log error "invalid phone number in SMS_TO (digits only, with an optional leading +)"
      return 1
    }
  done
  ((${#LIST[@]} > 0))
}

# deliver_email EVENT SUBJECT BODY
# fd 9 is the state lock; close it so no child process can keep it open.
deliver_email() {
  if is_true "$DRY_RUN"; then
    printf '[dry-run] would send %s email via %s\nSubject: %s\n\n%s\n\n' \
      "$1" "$EMAIL_CHANNEL" "$2" "$3"
  elif "email_${EMAIL_CHANNEL}_send" "$@" 9>&-; then
    log info "$1 email sent via $EMAIL_CHANNEL"
  else
    log error "$1 email could not be sent via $EMAIL_CHANNEL"
    return 1
  fi
}

# deliver_sms EVENT MESSAGE
deliver_sms() {
  local message="${2:0:SMS_MAX_LENGTH}"
  if is_true "$DRY_RUN"; then
    printf '[dry-run] would send %s SMS via %s\n%s\n\n' "$1" "$SMS_PROVIDER" "$message"
  elif "sms_${SMS_PROVIDER}_send" "$1" "$message" 9>&-; then
    log info "$1 SMS sent via $SMS_PROVIDER"
  else
    log error "$1 SMS could not be sent via $SMS_PROVIDER"
    return 1
  fi
}

# Persist a delivery straight away, so a crash cannot cause a duplicate.
record_delivery() {
  is_true "$DRY_RUN" || state_save
}

email_due() {
  local last
  [[ "$EMAIL_STATUS" == ready ]] || return 1
  if [[ "$LEVEL" == critical ]]; then
    cooldown_over "$1" "$S_EMAIL_CRITICAL_AT" "$CRITICAL_COOLDOWN_MINUTES"
  else
    # A recent critical email already covers the warning tier.
    last="$S_EMAIL_WARNING_AT"
    ((S_EMAIL_CRITICAL_AT <= last)) || last="$S_EMAIL_CRITICAL_AT"
    cooldown_over "$1" "$last" "$WARNING_COOLDOWN_MINUTES"
  fi
}

sms_due() {
  [[ "$SMS_STATUS" == ready && "$LEVEL" == critical ]] &&
    cooldown_over "$1" "$S_SMS_AT" "$CRITICAL_COOLDOWN_MINUTES"
}

# notify_alert NOW
notify_alert() {
  local now="$1" rc=0 threshold="$WARNING_LOAD" attempted=false
  [[ "$LEVEL" != critical ]] || threshold="$CRITICAL_LOAD"

  if email_due "$now"; then
    attempted=true
    if deliver_email "$LEVEL" \
      "[${LEVEL^^}] $HOST_LABEL: load $LOAD_VALUE ($LOAD_WINDOW) >= $threshold" \
      "Host: $HOST_LABEL
Level: ${LEVEL^^} (load $LOAD_VALUE, window $LOAD_WINDOW, threshold $threshold)
Time: $(format_time "$now")
Incident since: $(format_time "$S_SINCE") (peak load $S_PEAK)

$SNAPSHOT"; then
      if [[ "$LEVEL" == critical ]]; then
        S_EMAIL_CRITICAL_AT="$now"
      else
        S_EMAIL_WARNING_AT="$now"
      fi
      S_EMAIL_NOTIFIED=1
      record_delivery || rc=1
    else
      rc=1
    fi
  fi

  if sms_due "$now"; then
    attempted=true
    if deliver_sms critical \
      "CRITICAL $HOST_LABEL load $LOAD_1/$LOAD_5/$LOAD_15 (limit $threshold)${SUMMARY:+, $SUMMARY}"; then
      S_SMS_AT="$now"
      S_SMS_NOTIFIED=1
      record_delivery || rc=1
    else
      rc=1
    fi
  fi

  is_true "$attempted" ||
    log info "level $LEVEL (load $LOAD_WINDOW=$LOAD_VALUE); nothing due (cooldown or no usable channel)"
  return "$rc"
}

# notify_recovery NOW - tell each channel that delivered an alert. The flag
# stays set after a failure, so the next check tries again.
notify_recovery() {
  local now="$1" rc=0 duration
  if ((S_EMAIL_NOTIFIED == 0 && S_SMS_NOTIFIED == 0)); then
    log debug "level ok (load $LOAD_WINDOW=$LOAD_VALUE)"
    return 0
  fi
  ((S_ENDED >= S_SINCE)) || S_ENDED="$S_SINCE"
  duration="$(format_duration $((S_ENDED - S_SINCE)))"

  if ((S_EMAIL_NOTIFIED == 1)) && [[ "$EMAIL_STATUS" != invalid ]]; then
    [[ -n "${SNAPSHOT:-}" ]] || metrics_snapshot
    if ! is_true "$RECOVERY_NOTIFY" || [[ "$EMAIL_STATUS" == disabled ]] ||
      deliver_email recovery \
        "[RECOVERED] $HOST_LABEL: load $LOAD_VALUE ($LOAD_WINDOW) < $WARNING_LOAD" \
        "Host: $HOST_LABEL
Level: OK (load $LOAD_VALUE, window $LOAD_WINDOW, warning threshold $WARNING_LOAD)
Time: $(format_time "$now")
Incident: started $(format_time "$S_SINCE"), lasted $duration, peak load $S_PEAK

$SNAPSHOT"; then
      S_EMAIL_NOTIFIED=0
      record_delivery || rc=1
    else
      rc=1
    fi
  fi

  if ((S_SMS_NOTIFIED == 1)) && [[ "$SMS_STATUS" != invalid ]]; then
    if ! is_true "$RECOVERY_NOTIFY" || [[ "$SMS_STATUS" == disabled ]] ||
      deliver_sms recovery \
        "RECOVERED $HOST_LABEL load $LOAD_1/$LOAD_5/$LOAD_15 after $duration (peak $S_PEAK)"; then
      S_SMS_NOTIFIED=0
      record_delivery || rc=1
    else
      rc=1
    fi
  fi
  return "$rc"
}

# notify_test CHANNEL - ignores thresholds and cooldowns, touches no state.
notify_test() {
  local want="$1" rc=0 attempted=false
  if [[ "$want" != sms && "$EMAIL_STATUS" == ready ]]; then
    attempted=true
    deliver_email test "[TEST] $HOST_LABEL: $PROG test alert" \
      "This is a test message from $PROG on $HOST_LABEL.

$SNAPSHOT" || rc=1
  fi
  if [[ "$want" != email && "$SMS_STATUS" == ready ]]; then
    attempted=true
    deliver_sms test "TEST $HOST_LABEL: $PROG test alert" || rc=1
  fi
  if [[ "$want" != sms && "$EMAIL_STATUS" == invalid ]] ||
    [[ "$want" != email && "$SMS_STATUS" == invalid ]]; then
    return 2
  fi
  if ! is_true "$attempted"; then
    log error "no enabled channel to test for '$want'"
    return 2
  fi
  return "$rc"
}
