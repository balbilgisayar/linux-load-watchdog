#!/usr/bin/env bats
# Wire format of each delivery adapter.

load helper

setup() { common_setup; }
teardown() { stop_server; }

@test "netgsm: request payload and basic auth" {
  start_server
  config SMS_PROVIDER=netgsm "NETGSM_API_URL=$HTTP_URL/netgsm" NETGSM_USERCODE=user \
    "NETGSM_PASSWORD='p\"a\\ss'" NETGSM_MSGHEADER=SENDER SMS_TO=0000000001,0000000002 \
    NETGSM_ENCODING=tr NETGSM_IYS_FILTER=0
  watchdog --test-alert=sms
  assert_equal "$(request 0 '.json | del(.messages) | tojson')" \
    '{"msgheader":"SENDER","encoding":"tr","iysfilter":"0"}'
  assert_equal "$(request 0 '[.json.messages[].no] | join(" ")')" "0000000001 0000000002"
  assert_contains "$(request 0 '.json.messages[1].msg')" "TEST test-host"
  assert_equal "$(request 0 '.headers.authorization | ltrimstr("Basic ") | @base64d')" 'user:p"a\ss'
}

@test "netgsm: only code 00 counts as accepted" {
  start_server
  config SMS_PROVIDER=netgsm "NETGSM_API_URL=$HTTP_URL" NETGSM_USERCODE=user \
    NETGSM_PASSWORD=pass NETGSM_MSGHEADER=SENDER SMS_TO=0000000001
  set_reply 200 '{"code":"00","jobid":"1"}'
  watchdog --test-alert=sms
  set_reply 200 '{"code":"30"}'
  run watchdog --test-alert=sms
  assert_equal "$status" 1
  assert_contains "$output" "code: 30"
  set_reply 406 '{"code": "40"}'
  run watchdog --test-alert=sms
  assert_equal "$status" 1
  assert_contains "$output" "code: 40"
  set_reply 200 'not json'
  run watchdog --test-alert=sms
  assert_equal "$status" 1
}

@test "netgsm: every account setting is required" {
  config SMS_PROVIDER=netgsm NETGSM_API_URL=http://localhost SMS_TO=0000000001
  run watchdog --test-alert=sms
  assert_equal "$status" 2
  assert_contains "$output" "NETGSM_USERCODE NETGSM_PASSWORD NETGSM_MSGHEADER"
}

@test "sms: messages fit in one 160-character segment" {
  use_webhooks
  HOST_LABEL="$(printf 'h%.0s' {1..200})" watchdog --test-alert=sms
  assert_equal "$(request 0 '.json.message | length')" 160
}

@test "smtp: envelope, headers and body" {
  start_server
  config EMAIL_CHANNEL=smtp SMTP_HOST=localhost "SMTP_PORT=$SMTP_TEST_PORT" SMTP_SECURITY=none \
    EMAIL_FROM=from@test EMAIL_TO=a@test,b@test
  set_load 16
  watchdog
  assert_equal "$(request 0 .smtp_from)" "<from@test>"
  assert_equal "$(request 0 '.smtp_to | join(" ")')" "<a@test> <b@test>"
  local data
  data="$(request 0 .data)"
  assert_contains "$data" "To: a@test, b@test"
  assert_contains "$data" "Subject: [WARNING] test-host: load 16 (1m) >= 15"
  assert_contains "$data" "Memory: 75% used"
}

@test "smtp: starttls refuses a server without TLS" {
  start_server
  config EMAIL_CHANNEL=smtp SMTP_HOST=localhost "SMTP_PORT=$SMTP_TEST_PORT" \
    EMAIL_FROM=from@test EMAIL_TO=a@test
  run watchdog --test-alert=email
  assert_equal "$status" 1
  [ ! -e "$MOCK/requests.jsonl" ]
}

@test "sendmail: arguments, message and failure status" {
  cat >"$T/sendmail" <<STUB
#!/bin/sh
echo "\$*" >"$T/args"
cat >"$T/message"
[ ! -e "$T/fail" ]
STUB
  chmod +x "$T/sendmail"
  config EMAIL_CHANNEL=sendmail "SENDMAIL_PATH=$T/sendmail" EMAIL_FROM=from@test EMAIL_TO=a@test,b@test
  watchdog --test-alert=email
  assert_equal "$(<"$T/args")" "-i -f from@test a@test b@test"
  assert_contains "$(<"$T/message")" "Subject: [TEST] test-host"
  touch "$T/fail"
  run watchdog --test-alert=email
  assert_equal "$status" 1
}

@test "secrets never appear in curl's arguments" {
  local real
  real="$(command -v curl)"
  mkdir "$T/bin"
  printf '#!/bin/sh\nprintf "%%s " "$@" >>"%s"\necho >>"%s"\nexec "%s" "$@"\n' "$T/curl_args" "$T/curl_args" "$real" >"$T/bin/curl"
  chmod +x "$T/bin/curl"
  start_server
  config EMAIL_CHANNEL=webhook "EMAIL_WEBHOOK_URL=$HTTP_URL/s3cret" \
    'EMAIL_WEBHOOK_AUTH_HEADER="X-Key: s3cret"' SMS_PROVIDER=netgsm "NETGSM_API_URL=$HTTP_URL" \
    NETGSM_USERCODE=user NETGSM_PASSWORD=s3cret NETGSM_MSGHEADER=SENDER SMS_TO=0000000001
  PATH="$T/bin:$PATH" watchdog --test-alert
  assert_equal "$(wc -l <"$T/curl_args")" 2
  refute_contains "$(<"$T/curl_args")" s3cret
}

@test "unknown adapters are rejected" {
  config SMS_PROVIDER=../../evil
  run watchdog --test-alert=sms
  assert_equal "$status" 2
  assert_contains "$output" "unknown sms adapter"
}
