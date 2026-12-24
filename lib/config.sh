# shellcheck shell=bash
# Configuration loading. The file is parsed, never sourced, so it cannot
# execute code. Precedence: environment, then file, then defaults.

readonly SYSTEM_CONFIG="/etc/linux-load-watchdog/config.env"

# Custom adapters may define their own settings under the EMAIL_/SMS_ prefixes.
readonly KEY_PATTERN='^((WARNING|CRITICAL|EMAIL|SMTP|SENDMAIL|SMS|NETGSM)_[A-Z0-9_]+|LOAD_WINDOW|RECOVERY_NOTIFY|HOST_LABEL|TOP_PROCESSES|STATE_DIR|HTTP_TIMEOUT_SECONDS|PROC_ROOT)$'

config_defaults() {
  : "${WARNING_LOAD:=15}" "${CRITICAL_LOAD:=25}" "${LOAD_WINDOW:=1m}"
  : "${WARNING_COOLDOWN_MINUTES:=30}" "${CRITICAL_COOLDOWN_MINUTES:=15}"
  : "${RECOVERY_NOTIFY:=true}" "${TOP_PROCESSES:=10}"
  : "${STATE_DIR:=/var/lib/linux-load-watchdog}" "${HTTP_TIMEOUT_SECONDS:=15}"
  : "${PROC_ROOT:=/proc}" "${HOST_LABEL:=$(uname -n)}"
  : "${EMAIL_CHANNEL:=none}" "${EMAIL_FROM:=}" "${EMAIL_TO:=}"
  : "${SMTP_HOST:=}" "${SMTP_PORT:=587}" "${SMTP_SECURITY:=starttls}"
  : "${SMTP_USER:=}" "${SMTP_PASSWORD:=}" "${SENDMAIL_PATH:=/usr/sbin/sendmail}"
  : "${EMAIL_WEBHOOK_URL:=}" "${EMAIL_WEBHOOK_AUTH_HEADER:=}"
  : "${SMS_PROVIDER:=none}" "${SMS_TO:=}"
  : "${SMS_WEBHOOK_URL:=}" "${SMS_WEBHOOK_AUTH_HEADER:=}"
  : "${NETGSM_API_URL:=}" "${NETGSM_USERCODE:=}" "${NETGSM_PASSWORD:=}"
  : "${NETGSM_MSGHEADER:=}" "${NETGSM_ENCODING:=}" "${NETGSM_IYS_FILTER:=}"
}

config_parse_file() {
  local file="$1" line key value number=0
  local assignment='^(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
  local double_quoted='^"([^"]*)"([[:space:]]+#.*)?$'
  local single_quoted="^'([^']*)'([[:space:]]+#.*)?\$"
  local -A from_env=()
  # Remember what the environment provided so that it wins over the file, while
  # a key repeated within the file still resolves to its last value.
  while IFS= read -r key; do from_env["$key"]=1; done < <(compgen -e)

  while IFS= read -r line || [[ -n "$line" ]]; do
    number=$((number + 1))
    line="$(trim "$line")"
    [[ -n "$line" && "$line" != \#* ]] || continue
    if [[ ! "$line" =~ $assignment ]]; then
      log error "$file:$number: expected KEY=value"
      return 1
    fi
    key="${BASH_REMATCH[2]}"
    value="$(trim "${BASH_REMATCH[3]}")"
    if [[ "$value" =~ $double_quoted || "$value" =~ $single_quoted ]]; then
      value="${BASH_REMATCH[1]}"
    elif [[ "$value" == [\"\']* ]]; then
      log error "$file:$number: malformed quoting in $key"
      return 1
    elif [[ "$value" == \#* ]]; then
      value=""
    else
      value="$(trim "${value%%[[:space:]]\#*}")"
    fi
    if [[ ! "$key" =~ $KEY_PATTERN ]]; then
      log warn "$file:$number: ignoring unknown setting $key"
      continue
    fi
    [[ -n "${from_env[$key]:-}" ]] || printf -v "$key" '%s' "$value"
  done <"$file"
}

config_load() {
  local mode
  CONFIG_FILE="${1:-${LOAD_WATCHDOG_CONFIG:-}}"
  if [[ -z "$CONFIG_FILE" ]]; then
    if [[ -e "$ROOT_DIR/.env" ]]; then
      CONFIG_FILE="$ROOT_DIR/.env"
    elif [[ -e "$SYSTEM_CONFIG" ]]; then
      CONFIG_FILE="$SYSTEM_CONFIG"
    fi
  fi
  if [[ -n "$CONFIG_FILE" ]]; then
    if [[ ! -f "$CONFIG_FILE" || ! -r "$CONFIG_FILE" ]]; then
      log error "cannot read config file: $CONFIG_FILE"
      return 1
    fi
    mode="$(stat -L -c %a "$CONFIG_FILE")" || return 1
    if ((8#$mode & 4)); then
      log warn "$CONFIG_FILE is world-readable and may hold secrets; run chmod 600 on it"
    fi
    config_parse_file "$CONFIG_FILE" || return 1
  fi
  config_defaults
  HOST_LABEL="${HOST_LABEL//[[:cntrl:]]/}"
}

# check_int NAME MIN MAX
check_int() {
  if [[ ! "${!1}" =~ ^[0-9]{1,6}$ ]] || ((10#${!1} < $2 || 10#${!1} > $3)); then
    log error "$1 must be a whole number from $2 to $3 (got '${!1}')"
    return 1
  fi
  printf -v "$1" '%d' "$((10#${!1}))"
}

config_validate() {
  local rc=0 name
  for name in WARNING_LOAD CRITICAL_LOAD; do
    if ! is_load "${!name}" || (($(to_centi "${!name}") == 0)); then
      log error "$name must be a positive number with at most two decimals (got '${!name}')"
      rc=1
    fi
  done
  if ((rc == 0)) && (($(to_centi "$CRITICAL_LOAD") <= $(to_centi "$WARNING_LOAD"))); then
    log error "CRITICAL_LOAD ($CRITICAL_LOAD) must be greater than WARNING_LOAD ($WARNING_LOAD)"
    rc=1
  fi
  [[ "$LOAD_WINDOW" =~ ^(1m|5m|15m|max)$ ]] || {
    log error "LOAD_WINDOW must be 1m, 5m, 15m or max (got '$LOAD_WINDOW')"
    rc=1
  }
  [[ "$RECOVERY_NOTIFY" =~ ^(true|false)$ ]] || {
    log error "RECOVERY_NOTIFY must be true or false (got '$RECOVERY_NOTIFY')"
    rc=1
  }
  [[ "$STATE_DIR" == /* ]] || {
    log error "STATE_DIR must be an absolute path (got '$STATE_DIR')"
    rc=1
  }
  check_int WARNING_COOLDOWN_MINUTES 1 10080 || rc=1
  check_int CRITICAL_COOLDOWN_MINUTES 1 10080 || rc=1
  check_int TOP_PROCESSES 1 100 || rc=1
  check_int HTTP_TIMEOUT_SECONDS 1 300 || rc=1
  return "$rc"
}
