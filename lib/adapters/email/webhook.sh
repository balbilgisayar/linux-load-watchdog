# shellcheck shell=bash
# Posts the full alert as JSON to an HTTP endpoint (mail API, chat relay...).

email_webhook_validate() {
  require_command curl && require_http_url EMAIL_WEBHOOK_URL
}

email_webhook_send() {
  local json
  split_list "$EMAIL_TO"
  json="$(printf '{"event":%s,"host":%s,"subject":%s,"text":%s,"from":%s,"to":%s,"load":{"1m":%s,"5m":%s,"15m":%s},"timestamp":%s}' \
    "$(json_string "$1")" "$(json_string "$HOST_LABEL")" \
    "$(json_string "$2")" "$(json_string "$3")" \
    "$(json_string "$EMAIL_FROM")" "$(json_array "${LIST[@]}")" \
    "$LOAD_1" "$LOAD_5" "$LOAD_15" "$(now_epoch)")"
  http_post_json "$EMAIL_WEBHOOK_URL" "$json" "$EMAIL_WEBHOOK_AUTH_HEADER"
}
