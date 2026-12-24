# shellcheck shell=bash
# Email through a local sendmail-compatible binary (Postfix, Exim, msmtp...).

email_sendmail_validate() {
  validate_email_addresses || return 1
  [[ -x "$SENDMAIL_PATH" ]] || {
    log error "SENDMAIL_PATH is not executable: $SENDMAIL_PATH"
    return 1
  }
}

email_sendmail_send() {
  split_list "$EMAIL_TO"
  email_message "$2" "$3" |
    timeout "$HTTP_TIMEOUT_SECONDS" "$SENDMAIL_PATH" -i -f "$EMAIL_FROM" "${LIST[@]}"
}
