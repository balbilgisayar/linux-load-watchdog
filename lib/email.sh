# shellcheck shell=bash
# Address validation and RFC 5322 message building for the mail adapters.

validate_email_addresses() {
  local address pattern='^[^][:space:]<>",@-][^][:space:]<>",@]*@[^][:space:]<>",@]+$'
  require_vars EMAIL_FROM EMAIL_TO || return 1
  split_list "$EMAIL_TO"
  for address in "$EMAIL_FROM" "${LIST[@]}"; do
    [[ "$address" =~ $pattern ]] || {
      log error "invalid email address '$address' (use plain user@host form)"
      return 1
    }
  done
  ((${#LIST[@]} > 0))
}

# email_message SUBJECT BODY - print the message with LF line endings.
email_message() {
  local subject="${1//[[:cntrl:]]/}" recipients
  if [[ "$subject" == *[!\ -~]* ]]; then
    subject="=?UTF-8?B?$(printf '%s' "$subject" | base64 -w0)?="
  fi
  split_list "$EMAIL_TO"
  printf -v recipients '%s, ' "${LIST[@]}"
  printf '%s\n' \
    "From: $EMAIL_FROM" \
    "To: ${recipients%, }" \
    "Subject: $subject" \
    "Date: $(date -R)" \
    "Message-ID: <$(now_epoch).$$.$RANDOM@${EMAIL_FROM##*@}>" \
    "Auto-Submitted: auto-generated" \
    "MIME-Version: 1.0" \
    "Content-Type: text/plain; charset=UTF-8" \
    "Content-Transfer-Encoding: 8bit" \
    "" \
    "$2"
}
