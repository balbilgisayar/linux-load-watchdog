# shellcheck shell=bash
# Netgsm REST v2 adapter. All account details come from NETGSM_* settings.

sms_netgsm_validate() {
  require_command curl && require_http_url NETGSM_API_URL &&
    require_vars NETGSM_USERCODE NETGSM_PASSWORD NETGSM_MSGHEADER && validate_sms_recipients
}

sms_netgsm_send() {
  local message number json code="" rc=0 sep="" messages="" extra=""
  local code_pattern='"code"[[:space:]]*:[[:space:]]*"?([0-9]+)'
  message="$(json_string "$2")"
  split_list "$SMS_TO"
  for number in "${LIST[@]}"; do
    messages+="$sep{\"msg\":$message,\"no\":$(json_string "$number")}"
    sep=","
  done
  [[ -z "$NETGSM_ENCODING" ]] || extra+=",\"encoding\":$(json_string "$NETGSM_ENCODING")"
  [[ -z "$NETGSM_IYS_FILTER" ]] || extra+=",\"iysfilter\":$(json_string "$NETGSM_IYS_FILTER")"
  json="{\"msgheader\":$(json_string "$NETGSM_MSGHEADER"),\"messages\":[$messages]$extra}"

  http_post_json "$NETGSM_API_URL" "$json" "" "$NETGSM_USERCODE:$NETGSM_PASSWORD" || rc=1
  # The outcome is in the response's code field; "00" means accepted.
  [[ "$HTTP_BODY" =~ $code_pattern ]] && code="${BASH_REMATCH[1]}"
  if ((rc != 0)) || [[ "$code" != 00 ]]; then
    log error "Netgsm did not accept the message (code: ${code:-none})"
    return 1
  fi
}
