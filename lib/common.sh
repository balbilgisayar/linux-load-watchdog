# shellcheck shell=bash
# Logging and small pure-Bash helpers.

log() {
  local level="$1"
  shift
  [[ "$level" != debug || "${VERBOSE:-false}" == true ]] || return 0
  printf '%(%Y-%m-%dT%H:%M:%S%z)T %s: %s\n' -1 "${level^^}" "$*" >&2
}

die() {
  local code="$1"
  shift
  log error "$*"
  exit "$code"
}

is_true() { [[ "$1" == true ]]; }

now_epoch() { printf '%(%s)T' -1; }

format_time() {
  if (($1 > 0)); then
    printf '%(%Y-%m-%d %H:%M:%S %z)T' "$1"
  else
    printf 'never'
  fi
}

format_duration() {
  local minutes=$(($1 / 60))
  if ((minutes >= 60)); then
    printf '%dh %dm' $((minutes / 60)) $((minutes % 60))
  else
    printf '%dm' "$minutes"
  fi
}

is_load() { [[ "$1" =~ ^[0-9]{1,6}(\.[0-9]{1,2})?$ ]]; }

# Convert "12.5" to 1250 so loads can be compared with integer arithmetic.
to_centi() {
  local int="${1%%.*}" frac=""
  [[ "$1" != *.* ]] || frac="${1#*.}"
  frac="${frac}00"
  printf '%d' $((10#$int * 100 + 10#${frac:0:2}))
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  printf '%s' "${s%"${s##*[![:space:]]}"}"
}

# Split a comma-separated list into the global array LIST, dropping blanks.
split_list() {
  local item items
  LIST=()
  IFS=',' read -r -a items <<<"$1"
  for item in "${items[@]}"; do
    item="$(trim "$item")"
    [[ -z "$item" ]] || LIST+=("$item")
  done
}

# Print a value as a quoted JSON string.
json_string() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  s="${s//[[:cntrl:]]/}"
  printf '"%s"' "$s"
}

# Print the arguments as a JSON array of strings.
json_array() {
  local item sep="" out=""
  for item in "$@"; do
    out+="$sep$(json_string "$item")"
    sep=","
  done
  printf '[%s]' "$out"
}

# require_vars NAME... - fail, naming every variable that is empty.
require_vars() {
  local name missing=()
  for name in "$@"; do
    [[ -n "${!name:-}" ]] || missing+=("$name")
  done
  ((${#missing[@]} == 0)) || {
    log error "missing required setting(s): ${missing[*]}"
    return 1
  }
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || {
    log error "required command not found: $1"
    return 1
  }
}
