#!/usr/bin/env bats
# Installer behaviour (staged into a temporary root) and repository hygiene.

load helper

setup() {
  common_setup
  export DESTDIR="$T/root"
}

install_sh() { "$PROJECT/install.sh" "$@"; }

@test "install --systemd stages a working, private installation" {
  install_sh --systemd
  assert_equal "$(stat -c %a "$DESTDIR/etc/linux-load-watchdog/config.env")" 600
  grep -q '^ExecStart=/usr/local/bin/linux-load-watchdog ' \
    "$DESTDIR/etc/systemd/system/linux-load-watchdog.service"
  [ -e "$DESTDIR/etc/systemd/system/linux-load-watchdog.timer" ]
  [ ! -e "$DESTDIR/etc/cron.d/linux-load-watchdog" ]
  run "$DESTDIR/usr/local/bin/linux-load-watchdog" --status \
    --config "$DESTDIR/etc/linux-load-watchdog/config.env"
  assert_equal "$status" 0
}

@test "reinstalling switches scheduler and keeps the config" {
  install_sh --systemd
  echo 'WARNING_LOAD=3' >"$DESTDIR/etc/linux-load-watchdog/config.env"
  install_sh --cron --prefix /opt/tools
  grep -q '^\* \* \* \* \* root /opt/tools/bin/linux-load-watchdog ' \
    "$DESTDIR/etc/cron.d/linux-load-watchdog"
  [ ! -e "$DESTDIR/etc/systemd/system/linux-load-watchdog.timer" ]
  assert_equal "$(<"$DESTDIR/etc/linux-load-watchdog/config.env")" WARNING_LOAD=3
}

@test "uninstall keeps config unless --purge is given" {
  install_sh --cron
  install_sh --uninstall
  [ ! -e "$DESTDIR/usr/local/bin/linux-load-watchdog" ]
  [ ! -e "$DESTDIR/usr/local/lib/linux-load-watchdog" ]
  [ ! -e "$DESTDIR/etc/cron.d/linux-load-watchdog" ]
  [ -e "$DESTDIR/etc/linux-load-watchdog/config.env" ]
  install_sh --uninstall --purge
  [ ! -e "$DESTDIR/etc/linux-load-watchdog" ]
}

@test "installer rejects bad options" {
  run install_sh --prefix relative
  assert_equal "$status" 2
  run install_sh --purge
  assert_equal "$status" 2
}

@test ".env.example is valid and matches the built-in defaults" {
  local key value
  cp "$PROJECT/.env.example" "$CONFIG"
  chmod 600 "$CONFIG"
  run watchdog --dry-run
  assert_equal "$status" 0
  refute_contains "$output" "unknown setting"
  while IFS='=' read -r key value; do
    [[ -z "$value" || "$value" == none ]] ||
      grep -qF "\${$key:=$value}" "$PROJECT/lib/config.sh" || {
      echo "default differs for $key"
      return 1
    }
  done < <(grep -E '^[A-Z]' "$PROJECT/.env.example")
}

@test "README documents exactly the settings in .env.example" {
  diff <(grep -oE '^[A-Z0-9_]+=' "$PROJECT/.env.example" | tr -d = | sort) \
    <(grep -oE '^\| `[A-Z0-9_]+`' "$PROJECT/README.md" | tr -d '|` ' | sort)
}

@test "shipped code contains no IP addresses or phone numbers" {
  run grep -rnE '\b([0-9]{1,3}\.){3}[0-9]{1,3}\b|\+?[1-9][0-9]{9,}' \
    "$PROJECT/bin" "$PROJECT/lib" "$PROJECT/packaging" "$PROJECT/install.sh" "$PROJECT/.env.example"
  assert_equal "$status:$output" "1:"
}
