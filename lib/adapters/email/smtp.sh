# shellcheck shell=bash
# Email through an SMTP server, using curl.

email_smtp_validate() {
  require_command curl && require_vars SMTP_HOST && validate_email_addresses &&
    check_int SMTP_PORT 1 65535 || return 1
  [[ "$SMTP_SECURITY" =~ ^(starttls|tls|none)$ ]] || {
    log error "SMTP_SECURITY must be starttls, tls or none (got '$SMTP_SECURITY')"
    return 1
  }
  [[ "$SMTP_HOST" != *[/@[:space:]]* ]] || {
    log error "SMTP_HOST must be a bare host name"
    return 1
  }
  [[ -z "$SMTP_USER" ]] || require_vars SMTP_PASSWORD
}

email_smtp_send() {
  local scheme=smtp recipient
  [[ "$SMTP_SECURITY" != tls ]] || scheme=smtps
  split_list "$EMAIL_TO"
  email_message "$2" "$3" | sed 's/$/\r/' |
    curl -q --silent --show-error --globoff --max-time "$HTTP_TIMEOUT_SECONDS" \
      --config <(
        curl_option url "$scheme://$SMTP_HOST:$SMTP_PORT"
        [[ "$SMTP_SECURITY" != starttls ]] || printf 'ssl-reqd\n'
        [[ -z "$SMTP_USER" ]] || curl_option user "$SMTP_USER:$SMTP_PASSWORD"
        curl_option mail-from "$EMAIL_FROM"
        for recipient in "${LIST[@]}"; do curl_option mail-rcpt "$recipient"; done
      ) \
      --upload-file - >/dev/null
}
