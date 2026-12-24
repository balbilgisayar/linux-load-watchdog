#!/usr/bin/env bash
# Installer for linux-load-watchdog.
set -euo pipefail

SRC="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
PREFIX="/usr/local"
DESTDIR="${DESTDIR:-}"
SCHEDULER=""
ACTION=install
PURGE=false

usage() {
  cat <<USAGE
Usage: sudo ./install.sh [--systemd | --cron | --no-schedule] [--prefix DIR]
       sudo ./install.sh --uninstall [--purge] [--prefix DIR]

  --systemd      Schedule with a systemd timer (default where systemd is running)
  --cron         Schedule with /etc/cron.d (default otherwise)
  --no-schedule  Install the program and config only
  --prefix DIR   Install under DIR (default: /usr/local)
  --uninstall    Remove the program and its schedule; keep config and state
  --purge        With --uninstall, also delete config and state

Set DESTDIR to stage files into another root without touching the live system.
USAGE
}

fail() {
  printf 'install.sh: %s\n' "$*" >&2
  exit 2
}

while (($#)); do
  case "$1" in
    --systemd) SCHEDULER=systemd ;;
    --cron) SCHEDULER=cron ;;
    --no-schedule) SCHEDULER=none ;;
    --prefix)
      [[ "${2:-}" =~ ^(/[A-Za-z0-9._+-]+)+$ ]] || fail "--prefix needs a plain absolute path"
      PREFIX="$2"
      shift
      ;;
    --uninstall) ACTION=uninstall ;;
    --purge) PURGE=true ;;
    --help | -h) usage; exit 0 ;;
    *) fail "unknown option '$1' (see --help)" ;;
  esac
  shift
done

[[ "$PURGE" == false || "$ACTION" == uninstall ]] || fail "--purge requires --uninstall"
[[ -n "$DESTDIR" || $EUID -eq 0 ]] || fail "must run as root (or set DESTDIR)"

# Every path that is ever removed ends in this program's own name.
APP_DIR="$DESTDIR$PREFIX/lib/linux-load-watchdog"
BIN_LINK="$DESTDIR$PREFIX/bin/linux-load-watchdog"
CONFIG_DIR="$DESTDIR/etc/linux-load-watchdog"
STATE_DIR="$DESTDIR/var/lib/linux-load-watchdog"
SERVICE_FILE="$DESTDIR/etc/systemd/system/linux-load-watchdog.service"
TIMER_FILE="$DESTDIR/etc/systemd/system/linux-load-watchdog.timer"
CRON_FILE="$DESTDIR/etc/cron.d/linux-load-watchdog"

live_systemd() { [[ -z "$DESTDIR" && -d /run/systemd/system ]]; }

remove_schedule() {
  if live_systemd && [[ -e "$TIMER_FILE" ]]; then
    systemctl disable --now linux-load-watchdog.timer || true
  fi
  rm -f "${TIMER_FILE:?}" "${SERVICE_FILE:?}" "${CRON_FILE:?}"
  if live_systemd; then systemctl daemon-reload; fi
}

# render TEMPLATE TARGET - install a template with the real binary directory.
render() {
  install -d -m 755 "$(dirname "$2")"
  sed "s|@BINDIR@|$PREFIX/bin|g" "$SRC/packaging/$1" >"$2"
  chmod 644 "$2"
}

if [[ "$ACTION" == uninstall ]]; then
  remove_schedule
  rm -f "${BIN_LINK:?}"
  rm -rf "${APP_DIR:?}"
  if [[ "$PURGE" == true ]]; then
    rm -rf "${CONFIG_DIR:?}" "${STATE_DIR:?}"
    echo "Removed linux-load-watchdog, its configuration and its state."
  else
    echo "Removed linux-load-watchdog. Kept $CONFIG_DIR and $STATE_DIR (use --purge to delete)."
  fi
  exit 0
fi

if [[ -z "$SCHEDULER" ]]; then
  if [[ -d /run/systemd/system ]]; then SCHEDULER=systemd; else SCHEDULER=cron; fi
fi
if [[ "$SCHEDULER" == systemd && -z "$DESTDIR" ]] && ! live_systemd; then
  fail "systemd is not running here; use --cron"
fi

for command in awk df flock ps timeout; do
  command -v "$command" >/dev/null || fail "required command not found: $command"
done
command -v curl >/dev/null ||
  echo "Note: curl is missing; only EMAIL_CHANNEL=sendmail works without it."

# Remove any previous schedule first, so switching methods never runs both.
remove_schedule

install -d -m 755 "$APP_DIR/bin" "$APP_DIR/lib/adapters/email" "$APP_DIR/lib/adapters/sms" \
  "$DESTDIR$PREFIX/bin"
install -m 755 "$SRC/bin/linux-load-watchdog" "$APP_DIR/bin/"
install -m 644 "$SRC"/lib/*.sh "$APP_DIR/lib/"
install -m 644 "$SRC"/lib/adapters/email/*.sh "$APP_DIR/lib/adapters/email/"
install -m 644 "$SRC"/lib/adapters/sms/*.sh "$APP_DIR/lib/adapters/sms/"
ln -sfn ../lib/linux-load-watchdog/bin/linux-load-watchdog "$BIN_LINK"

install -d -m 700 "$CONFIG_DIR" "$STATE_DIR"
if [[ -e "$CONFIG_DIR/config.env" ]]; then
  echo "Keeping existing $CONFIG_DIR/config.env"
else
  install -m 600 "$SRC/.env.example" "$CONFIG_DIR/config.env"
  echo "Created $CONFIG_DIR/config.env"
fi

case "$SCHEDULER" in
  systemd)
    render linux-load-watchdog.service "$SERVICE_FILE"
    render linux-load-watchdog.timer "$TIMER_FILE"
    if live_systemd; then
      systemctl daemon-reload
      systemctl enable --now linux-load-watchdog.timer
    fi
    ;;
  cron) render linux-load-watchdog.cron "$CRON_FILE" ;;
esac

cat <<DONE
Installed linux-load-watchdog (schedule: $SCHEDULER).

Next steps:
  1. Edit $CONFIG_DIR/config.env
  2. sudo $PREFIX/bin/linux-load-watchdog --test-alert
DONE
