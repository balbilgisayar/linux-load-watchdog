# shellcheck shell=bash
# Posts the SMS as JSON to an HTTP endpoint (provider gateway, n8n, Lambda...).

sms_webhook_validate() {
  require_command curl && require_http_url SMS_WEBHOOK_URL && validate_sms_recipients
}

sms_webhook_send() {
  local json
  split_list "$SMS_TO"
  json="$(printf '{"event":%s,"host":%s,"to":%s,"message":%s}' \
    "$(json_string "$1")" "$(json_string "$HOST_LABEL")" \
    "$(json_array "${LIST[@]}")" "$(json_string "$2")")"
  http_post_json "$SMS_WEBHOOK_URL" "$json" "$SMS_WEBHOOK_AUTH_HEADER"
}
