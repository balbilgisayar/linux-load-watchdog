#!/usr/bin/env bats
# End-to-end runs of the script against a mock /proc and a mock server.

load helper

setup() { common_setup; }
teardown() { stop_server; }

@test "healthy load sends nothing, prints nothing and writes no state" {
  use_webhooks
  run watchdog
  assert_equal "$status:$output" "0:"
  assert_equal "$(events)" ""
  [ ! -e "$STATE_DIR/state" ]
}

@test "warning sends an email with a snapshot, but no SMS" {
  use_webhooks
  config 'EMAIL_WEBHOOK_AUTH_HEADER="Authorization: Bearer s3cret"'
  set_load 15.00 9.00 4.00
  watchdog
  assert_equal "$(events)" "email:warning"
  assert_equal "$(request 0 .json.subject)" "[WARNING] test-host: load 15.00 (1m) >= 15"
  assert_contains "$(request 0 .json.text)" "Memory: 75% used"
  assert_contains "$(request 0 .json.text)" "Top processes by CPU"
  assert_equal "$(request 0 '.json.load["15m"] == 4')" true
  assert_equal "$(request 0 .headers.authorization)" "Bearer s3cret"
}

@test "critical sends both email and SMS" {
  use_webhooks
  set_load 26.10 20.00 10.00
  watchdog
  assert_equal "$(events)" "email:critical sms:critical"
  assert_equal "$(request 1 '.json.to | join(" ")')" "+0000000001 0000000002"
  assert_contains "$(request 1 .json.message)" "CRITICAL test-host load 26.10/20.00/10.00 (limit 25), mem 75%, disk"
}

@test "repeated checks are suppressed until the cooldown expires" {
  use_webhooks
  set_load 30
  watchdog
  watchdog
  age_state 14
  watchdog
  assert_equal "$(events)" "email:critical sms:critical"
  age_state 1
  watchdog
  assert_equal "$(events)" "email:critical sms:critical email:critical sms:critical"
}

@test "escalation alerts at once; flapping between tiers does not repeat" {
  use_webhooks
  for load in 16 26 16 26 16; do
    set_load "$load"
    watchdog
  done
  assert_equal "$(events)" "email:warning email:critical sms:critical"
}

@test "recovery is sent once, to each channel that was alerted" {
  use_webhooks
  set_load 31.50
  watchdog
  age_state 65
  set_load 2.00
  watchdog
  watchdog
  assert_equal "$(events)" "email:critical sms:critical email:recovery sms:recovery"
  assert_equal "$(request 2 .json.subject)" "[RECOVERED] test-host: load 2.00 (1m) < 15"
  assert_contains "$(request 3 .json.message)" "after 1h 5m (peak 31.50)"
}

@test "recovery from a warning does not send an SMS" {
  use_webhooks
  set_load 16
  watchdog
  set_load 1
  watchdog
  assert_equal "$(events)" "email:warning email:recovery"
}

@test "critical dropping to warning is not a recovery" {
  use_webhooks
  set_load 26
  watchdog
  set_load 16
  watchdog
  assert_equal "$(events)" "email:critical sms:critical"
}

@test "flapping around the threshold yields one alert and one recovery" {
  use_webhooks
  for load in 16 1 16 1 16 1; do
    set_load "$load"
    watchdog
  done
  assert_equal "$(events)" "email:warning email:recovery"
}

@test "RECOVERY_NOTIFY=false suppresses recovery messages" {
  use_webhooks
  config RECOVERY_NOTIFY=false
  set_load 26
  watchdog
  set_load 1
  watchdog
  assert_equal "$(events)" "email:critical sms:critical"
}

@test "failed deliveries exit 1 and are retried on the next check" {
  use_webhooks
  set_load 16
  set_reply 500
  run watchdog
  assert_equal "$status" 1
  assert_contains "$output" "rejected with status 500"
  set_reply 200
  watchdog
  watchdog
  assert_equal "$(events)" "email:warning email:warning"
  set_load 1
  set_reply 503
  run watchdog
  assert_equal "$status" 1
  set_reply 200
  watchdog
  watchdog
  assert_equal "$(events)" "email:warning email:warning email:recovery email:recovery"
}

@test "a misconfigured channel is reported but does not block the other" {
  use_webhooks
  config SMS_TO=
  set_load 26
  run watchdog
  assert_equal "$status" 2
  assert_contains "$output" "missing required setting(s): SMS_TO"
  assert_equal "$(events)" "email:critical"
}

@test "nothing is sent when state cannot be saved" {
  use_webhooks
  printf 'a file, not a directory' >"$T/blocked"
  set_load 26
  STATE_DIR="$T/blocked" run watchdog
  assert_equal "$status" 1
  assert_equal "$(events)" ""
}

@test "a concurrent check is skipped" {
  use_webhooks
  mkdir -p "$STATE_DIR"
  set_load 26
  run flock "$STATE_DIR/lock" "$WATCHDOG" --config "$CONFIG"
  assert_equal "$status" 0
  assert_contains "$output" "another check is still running"
  assert_equal "$(events)" ""
}

@test "--dry-run prints alerts, sends nothing and leaves state alone" {
  use_webhooks
  set_load 26
  run watchdog --dry-run
  assert_equal "$status" 0
  assert_contains "$output" "[dry-run] would send critical email via webhook"
  assert_contains "$output" "[dry-run] would send critical SMS via webhook"
  assert_equal "$(events)" ""
  [ ! -e "$STATE_DIR" ]
}

@test "--test-alert ignores load, cooldown and state" {
  use_webhooks
  watchdog --test-alert
  assert_equal "$(events)" "email:test sms:test"
  watchdog --test-alert=sms
  assert_equal "$(events)" "email:test sms:test sms:test"
  watchdog --test-alert --dry-run >/dev/null
  assert_equal "$(events)" "email:test sms:test sms:test"
  [ ! -e "$STATE_DIR" ]
}

@test "--test-alert fails when delivery fails or no channel is enabled" {
  run watchdog --test-alert
  assert_equal "$status" 2
  use_webhooks
  set_reply 401
  run watchdog --test-alert
  assert_equal "$status" 1
}

@test "--status reports metrics and state without secrets or sending" {
  use_webhooks
  config 'SMS_WEBHOOK_AUTH_HEADER="X-Key: hunter2"'
  set_load 26
  watchdog
  run watchdog --status
  assert_equal "$status" 0
  assert_contains "$output" "Level:       CRITICAL"
  assert_contains "$output" "SMS:         webhook (ready)"
  assert_contains "$output" "peak load 26"
  assert_contains "$output" "Last warning email:  never"
  refute_contains "$output" hunter2
  refute_contains "$output" "$HTTP_URL"
  assert_equal "$(events)" "email:critical sms:critical"
}

@test "command line errors exit 2" {
  run "$WATCHDOG" --bogus
  assert_equal "$status" 2
  run "$WATCHDOG" --config "$T/missing"
  assert_equal "$status" 2
  run watchdog --status --test-alert
  assert_equal "$status" 2
  run watchdog --test-alert=fax
  assert_equal "$status" 2
}
