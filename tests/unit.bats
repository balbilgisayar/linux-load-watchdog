#!/usr/bin/env bats
# Functions tested in isolation, without network access.

load helper

setup() {
  common_setup
  ROOT_DIR="$PROJECT"
  source "$PROJECT/lib/common.sh"
  source "$PROJECT/lib/config.sh"
  source "$PROJECT/lib/metrics.sh"
  source "$PROJECT/lib/state.sh"
  source "$PROJECT/lib/email.sh"
}

@test "to_centi converts loads without floating point" {
  assert_equal "$(to_centi 15)" 1500
  assert_equal "$(to_centi 15.5)" 1550
  assert_equal "$(to_centi 0.09)" 9
  assert_equal "$(to_centi 08.08)" 808
}

@test "json_string produces valid JSON for hostile input" {
  local raw=$'quote " slash \\ tab \t line\nend \x01 & $(id)'
  assert_equal "$(json_string "$raw" | jq -r .)" $'quote " slash \\ tab \t line\nend  & $(id)'
}

@test "split_list trims entries and drops blanks" {
  split_list " a@b , ,c@d,"
  assert_equal "${#LIST[@]}:${LIST[*]}" "2:a@b c@d"
}

@test "config: quotes, comments, export, CRLF and no trailing newline" {
  config '# comment' 'export SMTP_HOST=mail # inline' 'SMTP_USER="a # b"' "SMTP_PASSWORD='p\"w\$x'" \
    $'EMAIL_FROM=me@host\r'
  printf 'EMAIL_TO=you@host' >>"$CONFIG"
  config_load "$CONFIG"
  assert_equal "$SMTP_HOST" mail
  assert_equal "$SMTP_USER" 'a # b'
  assert_equal "$SMTP_PASSWORD" 'p"w$x'
  assert_equal "$EMAIL_FROM" me@host
  assert_equal "$EMAIL_TO" you@host
}

@test "config: values are never executed" {
  config "SMTP_USER=\$(touch $T/pwned)" "SMTP_PASSWORD=\`touch $T/pwned\`"
  config_load "$CONFIG"
  assert_equal "$SMTP_USER" "\$(touch $T/pwned)"
  [ ! -e "$T/pwned" ]
}

@test "config: environment wins over the file, last file entry wins" {
  export WARNING_LOAD=7
  config WARNING_LOAD=3 CRITICAL_LOAD=8 CRITICAL_LOAD=9
  config_load "$CONFIG"
  assert_equal "$WARNING_LOAD/$CRITICAL_LOAD" 7/9
}

@test "config: unknown settings cannot change shell variables" {
  config PATH=/nowhere WARNING_LAOD=3
  run config_load "$CONFIG"
  assert_equal "$status" 0
  assert_contains "$output" "ignoring unknown setting PATH"
  config_load "$CONFIG" 2>/dev/null
  [ "$PATH" != /nowhere ]
}

@test "config: syntax errors name the line" {
  config WARNING_LOAD=3 'not an assignment'
  run config_load "$CONFIG"
  assert_equal "$status" 1
  assert_contains "$output" "config.env:2: expected KEY=value"
}

@test "config: invalid values are rejected" {
  local setting
  for setting in WARNING_LOAD=abc WARNING_LOAD=0 WARNING_LOAD=25 LOAD_WINDOW=2m \
    WARNING_COOLDOWN_MINUTES=0 CRITICAL_COOLDOWN_MINUTES=-1 RECOVERY_NOTIFY=yes STATE_DIR=rel; do
    run env "$setting" "$WATCHDOG" --config "$CONFIG" --dry-run
    assert_equal "$setting $status" "$setting 2"
  done
}

@test "metrics: tiers are inclusive at the threshold" {
  local load expected
  config_defaults
  while read -r load expected; do
    set_load "$load"
    metrics_read_load
    assert_equal "$load $LEVEL" "$load $expected"
  done <<'CASES'
14.99 ok
15.00 warning
24.99 warning
25.00 critical
100.00 critical
CASES
}

@test "metrics: LOAD_WINDOW selects the evaluated average" {
  config_defaults
  set_load 1.00 16.00 30.00
  LOAD_WINDOW=1m metrics_read_load && assert_equal "$LEVEL" ok
  LOAD_WINDOW=5m metrics_read_load && assert_equal "$LEVEL" warning
  LOAD_WINDOW=15m metrics_read_load && assert_equal "$LEVEL" critical
  LOAD_WINDOW=max metrics_read_load && assert_equal "$LOAD_VALUE" 30.00
}

@test "metrics: malformed or missing loadavg is an error" {
  config_defaults
  echo garbage >"$PROC_ROOT/loadavg"
  run metrics_read_load
  assert_equal "$status" 1
  rm "$PROC_ROOT/loadavg"
  run metrics_read_load
  assert_equal "$status" 1
  assert_contains "$output" "cannot read load averages"
}

@test "metrics: memory and swap percentages" {
  run metrics_memory
  assert_contains "$output" "Memory: 75% used (750 of 1000 MiB)"
  assert_contains "$output" "Swap:   50% used (100 of 200 MiB)"
}

@test "metrics: snapshot covers load, memory, disk and processes" {
  config_defaults
  TOP_PROCESSES=2
  metrics_read_load
  metrics_snapshot
  assert_contains "$SNAPSHOT" "Load average: 0.50 (1m)"
  assert_contains "$SNAPSHOT" "Uptime: 25h 0m"
  assert_contains "$SNAPSHOT" "Mounted on"
  assert_contains "$SNAPSHOT" "COMMAND"
  assert_contains "$SUMMARY" "mem 75%, disk /"
}

@test "state: round trip, and corrupt files are reset" {
  mkdir -p "$STATE_DIR"
  state_reset
  S_LEVEL=critical S_PEAK=30.25 S_SMS_AT=123
  state_save
  state_reset
  state_load
  assert_equal "$S_LEVEL $S_PEAK $S_SMS_AT" "critical 30.25 123"
  echo 'S_SMS_AT=$(id)' >>"$STATE_DIR/state"
  state_load 2>/dev/null
  assert_equal "$S_LEVEL $S_SMS_AT" "ok 0"
}

@test "cooldown_over: boundaries and clock moving backwards" {
  cooldown_over 1000 0 30
  ! cooldown_over 2799 1000 30 || false
  cooldown_over 2800 1000 30
  cooldown_over 500 1000 30
}

@test "email: addresses that could inject options or headers are rejected" {
  local address
  EMAIL_FROM=me@host
  for address in '-Cx@host' 'Name <a@host>' 'no-at-sign'; do
    EMAIL_TO="$address"
    run validate_email_addresses
    assert_equal "$status" 1
  done
  EMAIL_TO='a@host, b.c+d@host'
  validate_email_addresses
  EMAIL_FROM=$'me@host\nBcc:other@host'
  run validate_email_addresses
  assert_equal "$status" 1
}

@test "email: non-ASCII subjects are encoded" {
  EMAIL_FROM=me@host EMAIL_TO=you@host
  run email_message $'sunucu-\xc4\xb1' body
  assert_contains "$output" "Subject: =?UTF-8?B?c3VudWN1LcSx?="
}
