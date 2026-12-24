# shellcheck shell=bash
# Shared curl wrapper. Secrets are passed through a config file descriptor,
# never on the command line, so they do not show up in `ps`.

# curl_option NAME VALUE - print one curl config line, safely quoted.
curl_option() {
  local value="${2//[[:cntrl:]]/}"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s = "%s"\n' "$1" "$value"
}

# require_http_url NAME
require_http_url() {
  require_vars "$1" || return 1
  [[ "${!1}" =~ ^https?://[^[:space:]]+$ ]] || {
    log error "$1 must be an http:// or https:// URL"
    return 1
  }
}

# http_post_json URL JSON [AUTH_HEADER] [USER:PASSWORD]
# Sets HTTP_STATUS and HTTP_BODY; succeeds only on a 2xx response.
http_post_json() {
  local url="$1" json="$2" auth_header="${3:-}" basic="${4:-}" output
  HTTP_STATUS="" HTTP_BODY=""
  output="$(
    printf '%s' "$json" | curl -q --silent --show-error --globoff \
      --proto '=http,https' --max-time "$HTTP_TIMEOUT_SECONDS" --max-filesize 1048576 \
      --config <(
        curl_option url "$url"
        curl_option header "Content-Type: application/json"
        curl_option user-agent "$PROG/$VERSION"
        [[ -z "$auth_header" ]] || curl_option header "$auth_header"
        [[ -z "$basic" ]] || curl_option user "$basic"
      ) \
      --data-binary @- --write-out '\n%{http_code}' | tr -d '\0'
  )" || return 1
  HTTP_STATUS="${output##*$'\n'}"
  HTTP_BODY="${output%$'\n'*}"
  [[ "$HTTP_STATUS" == 2?? ]] || {
    log error "HTTP request was rejected with status $HTTP_STATUS"
    return 1
  }
}
