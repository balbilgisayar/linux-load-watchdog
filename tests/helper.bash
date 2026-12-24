# shellcheck shell=bash
# Shared fixtures. Every test gets its own /proc, state directory, config file
# and environment, so the suite can run in parallel.

PROJECT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WATCHDOG="$PROJECT/bin/linux-load-watchdog"

common_setup() {
  local name
  # Settings in the developer's shell, or a proxy, must not leak into tests.
  for name in $(compgen -e | grep -E '^(WARNING|CRITICAL|EMAIL|SMTP|SENDMAIL|SMS|NETGSM)_|_(proxy|PROXY)$|^(proxy|LOAD_WINDOW|RECOVERY_NOTIFY|TOP_PROCESSES|LOAD_WATCHDOG_CONFIG|DESTDIR)$'); do
    unset "$name"
  done
  T="$BATS_TEST_TMPDIR"
  CONFIG="$T/config.env"
  export STATE_DIR="$T/state" PROC_ROOT="$T/proc" HOST_LABEL="test-host"
  mkdir -p "$PROC_ROOT"
  printf '90000.10 1000.00\n' >"$PROC_ROOT/uptime"
  printf '%s\n' 'MemTotal: 1024000 kB' 'MemFree: 100000 kB' 'MemAvailable: 256000 kB' \
    'SwapTotal: 204800 kB' 'SwapFree: 102400 kB' >"$PROC_ROOT/meminfo"
  : >"$CONFIG"
  chmod 600 "$CONFIG"
  set_load 0.50
}

# set_load ONE [FIVE] [FIFTEEN]
set_load() {
  printf '%s %s %s 2/300 4242\n' "$1" "${2:-$1}" "${3:-$1}" >"$PROC_ROOT/loadavg"
}

config() { printf '%s\n' "$@" >>"$CONFIG"; }

watchdog() { "$WATCHDOG" --config "$CONFIG" "$@"; }

start_server() {
  local i
  MOCK="$T/mock"
  mkdir -p "$MOCK"
  python3 "$PROJECT/tests/mock_server.py" "$MOCK" 3>&- &
  SERVER_PID=$!
  for ((i = 0; i < 200; i++)); do
    [[ ! -s "$MOCK/http_port" ]] || break
    sleep 0.05
  done
  HTTP_URL="http://localhost:$(<"$MOCK/http_port")"
  SMTP_TEST_PORT="$(<"$MOCK/smtp_port")"
}

stop_server() {
  [[ -z "${SERVER_PID:-}" ]] || kill "$SERVER_PID" 2>/dev/null || true
}

use_webhooks() {
  start_server
  config EMAIL_CHANNEL=webhook "EMAIL_WEBHOOK_URL=$HTTP_URL/email" \
    SMS_PROVIDER=webhook "SMS_WEBHOOK_URL=$HTTP_URL/sms" "SMS_TO=+0000000001, 0000000002"
}

set_reply() {
  printf '%s' "$1" >"$MOCK/reply_status"
  printf '%s' "${2:-}" >"$MOCK/reply_body"
}

# events - "path:event" for each recorded webhook call, space separated.
events() {
  [[ ! -f "$MOCK/requests.jsonl" ]] ||
    jq -r '"\(.path | ltrimstr("/")):\(.json.event)"' "$MOCK/requests.jsonl" | paste -sd' '
}

# request INDEX JQ_FILTER
request() { jq -rs ".[$1] | $2" "$MOCK/requests.jsonl"; }

# age_state MINUTES - shift every recorded timestamp into the past.
age_state() {
  awk -F= -v OFS== -v s="$(($1 * 60))" \
    '$1 ~ /_AT$|SINCE$|ENDED$/ && $2 > 0 { $2 -= s } { print }' "$STATE_DIR/state" >"$T/aged"
  cat "$T/aged" >"$STATE_DIR/state"
}

assert_equal() {
  [[ "$1" == "$2" ]] || {
    printf 'expected: %s\nactual:   %s\n' "$2" "$1" >&2
    return 1
  }
}

assert_contains() {
  [[ "$1" == *"$2"* ]] || {
    printf 'expected to contain: %s\nactual: %s\n' "$2" "$1" >&2
    return 1
  }
}

refute_contains() {
  [[ "$1" != *"$2"* ]] || {
    printf 'expected not to contain: %s\nactual: %s\n' "$2" "$1" >&2
    return 1
  }
}
