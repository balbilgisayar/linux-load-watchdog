# linux-load-watchdog

Lightweight load monitoring for Linux servers, with tiered alerts. A small Bash program checks the 1, 5 and 15-minute load averages every minute and:

- at the **warning** tier (default: load ≥ 15), sends an email with a diagnostic snapshot;
- at the **critical** tier (default: load ≥ 25), sends that email plus an SMS;
- on **recovery**, tells every channel that was alerted.

Cooldowns keep repeated alerts in check, and all configuration lives in one file. There is no agent, daemon or database.

The snapshot contains load, memory, swap, disk usage and the top processes by CPU and memory. Only load triggers alerts; the rest is there to help you diagnose them.

## Requirements

Bash 4.4+, GNU coreutils, `awk`, `ps` (procps) and `flock` (util-linux), all standard on mainstream distributions. `curl` is needed for every channel except `sendmail`.

## Quick start

```bash
git clone https://github.com/balbilgisayar/linux-load-watchdog.git
cd linux-load-watchdog
sudo ./install.sh
```

Choose your channels and thresholds:

```bash
sudo nano /etc/linux-load-watchdog/config.env
```

Check that alerts arrive:

```bash
sudo linux-load-watchdog --test-alert
```

To try it without installing, copy `.env.example` to `.env`, set `STATE_DIR` to a directory you can write to, and run `./bin/linux-load-watchdog --dry-run`.

## Usage

| Command | Effect |
| --- | --- |
| `linux-load-watchdog` | Run one check and send whatever is due |
| `--status` | Show metrics, channel health and alert state; send nothing |
| `--test-alert[=email\|sms]` | Send a test message now, ignoring thresholds and cooldowns |
| `--dry-run` | Print what would be sent; send nothing, write no state |
| `--config FILE` | Use a specific configuration file |
| `--verbose` | Also log checks that need no action |

Exit status: `0` success, `1` runtime or delivery failure, `2` usage or configuration error.

## Scheduling

`install.sh` uses a systemd timer where systemd is running, and cron otherwise. Pass `--systemd` or `--cron` to choose. Re-running the installer upgrades the program, switches the scheduler cleanly and keeps your configuration.

### systemd

```bash
sudo ./install.sh --systemd
```

```bash
systemctl list-timers linux-load-watchdog.timer
```

```bash
journalctl -u linux-load-watchdog.service
```

### cron

```bash
sudo ./install.sh --cron
```

This writes `/etc/cron.d/linux-load-watchdog`, which runs every minute and logs to syslog with the tag `linux-load-watchdog`.

### Uninstall

```bash
sudo ./install.sh --uninstall
```

Add `--purge` to delete the configuration and state too.

## Architecture

```text
systemd timer / cron (every minute)
        │
        ▼
bin/linux-load-watchdog
        │
        ├─ lib/config.sh    parse and validate settings
        ├─ lib/metrics.sh   /proc/loadavg, /proc/meminfo, df, ps
        ├─ lib/state.sh     lock, cooldown timestamps, incident
        └─ lib/notify.sh    decide what is due, compose, route
                │
                ├─ lib/adapters/email/   smtp · sendmail · webhook
                └─ lib/adapters/sms/     webhook · netgsm
```

### Alert rules

| Situation | Email | SMS |
| --- | --- | --- |
| Load reaches warning | Yes, then once per warning cooldown | No |
| Load reaches critical | Yes, then once per critical cooldown | Yes, then once per critical cooldown |
| Critical drops to warning | No, until the warning cooldown ends | No |
| Load drops below warning | Recovery, if an alert was emailed | Recovery, if an alert was sent by SMS |

- **Escalation is immediate.** A warning cooldown never delays a critical alert.
- **Cooldowns outlive incidents.** If load flaps around a threshold you get one alert and one recovery per cooldown, not a pair every minute.
- **Failed deliveries are retried** on the next check. If a provider accepts a message but its reply times out, you may receive a duplicate.
- **Channels are independent.** A misconfigured channel is logged and sets exit status `2`, but the other channel still works.
- **No state, no alerts.** If `STATE_DIR` cannot be written (for example, because the disk is full), the check logs an error and exits `1` instead of alerting every minute. Watch for failed runs of the service.

## Configuration

Settings are read from the first of these that exists: `--config FILE`, `$LOAD_WATCHDOG_CONFIG`, `.env` in the project directory, `/etc/linux-load-watchdog/config.env`. Environment variables override the file.

| Setting | Default | Description |
| --- | --- | --- |
| `WARNING_LOAD` | `15` | Warning threshold (inclusive) |
| `CRITICAL_LOAD` | `25` | Critical threshold (inclusive); must exceed `WARNING_LOAD` |
| `LOAD_WINDOW` | `1m` | Average compared with the thresholds: `1m`, `5m`, `15m` or `max` |
| `WARNING_COOLDOWN_MINUTES` | `30` | Minimum gap between warning alerts |
| `CRITICAL_COOLDOWN_MINUTES` | `15` | Minimum gap between critical alerts, per channel |
| `RECOVERY_NOTIFY` | `true` | Send recovery messages |
| `HOST_LABEL` | host name | Server name shown in alerts |
| `TOP_PROCESSES` | `10` | Processes listed in the snapshot |
| `STATE_DIR` | `/var/lib/linux-load-watchdog` | State and lock directory |
| `HTTP_TIMEOUT_SECONDS` | `15` | Time limit per delivery attempt, for all channels |
| `EMAIL_CHANNEL` | `none` | `none`, `smtp`, `sendmail` or `webhook` |
| `EMAIL_FROM` | | Sender address (`smtp`, `sendmail`) |
| `EMAIL_TO` | | Comma-separated recipients (`smtp`, `sendmail`) |
| `SMTP_HOST` | | SMTP server |
| `SMTP_PORT` | `587` | SMTP port |
| `SMTP_SECURITY` | `starttls` | `starttls` (enforced), `tls` or `none` |
| `SMTP_USER` | | SMTP user; empty disables authentication |
| `SMTP_PASSWORD` | | SMTP password |
| `SENDMAIL_PATH` | `/usr/sbin/sendmail` | Sendmail-compatible binary |
| `EMAIL_WEBHOOK_URL` | | Endpoint for `EMAIL_CHANNEL=webhook` |
| `EMAIL_WEBHOOK_AUTH_HEADER` | | Optional full header, e.g. `"Authorization: Bearer <token>"` |
| `SMS_PROVIDER` | `none` | `none`, `webhook` or `netgsm` |
| `SMS_TO` | | Comma-separated phone numbers |
| `SMS_WEBHOOK_URL` | | Endpoint for `SMS_PROVIDER=webhook` |
| `SMS_WEBHOOK_AUTH_HEADER` | | Optional full header |
| `NETGSM_API_URL` | | Full REST v2 send URL from the Netgsm API documentation |
| `NETGSM_USERCODE` | | Netgsm API user |
| `NETGSM_PASSWORD` | | Netgsm API password |
| `NETGSM_MSGHEADER` | | Approved sender name |
| `NETGSM_ENCODING` | | Optional; `tr` for Turkish characters |
| `NETGSM_IYS_FILTER` | | Optional IYS filter, passed through unchanged |

Load is not normalised by CPU count. As a starting point, compare the thresholds with the output of `nproc`: the defaults suit a server with roughly 16 cores.

### Webhook payloads

Both webhooks receive a JSON `POST` and must answer with a 2xx status. `event` is `warning`, `critical`, `recovery` or `test`.

`EMAIL_CHANNEL=webhook`:

```json
{
  "event": "warning",
  "host": "web-1",
  "subject": "[WARNING] web-1: load 16.20 (1m) >= 15",
  "text": "Host: web-1\nLevel: WARNING ...",
  "from": "",
  "to": [],
  "load": {"1m": 16.20, "5m": 12.10, "15m": 8.40},
  "timestamp": 1700000000
}
```

`SMS_PROVIDER=webhook` (`message` is at most 160 bytes):

```json
{
  "event": "critical",
  "host": "web-1",
  "to": ["<number>"],
  "message": "CRITICAL web-1 load 26.10/20.00/10.00 (limit 25), mem 75%, disk / 81%"
}
```

### Adding a provider

Create `lib/adapters/sms/<name>.sh` defining `sms_<name>_validate` and `sms_<name>_send EVENT MESSAGE`, then set `SMS_PROVIDER=<name>`. Settings starting with `SMS_` are passed through from the configuration file. Email adapters work the same way; see [`lib/notify.sh`](lib/notify.sh) for the contract and [`lib/adapters/sms/webhook.sh`](lib/adapters/sms/webhook.sh) for a short example.

## Security

- The configuration file is parsed, never executed, and is installed with mode `600`.
- Credentials and URLs are handed to `curl` through a file descriptor, so they do not appear in the process list.
- Snapshots list command names only, because full command lines often contain secrets.
- `SMTP_SECURITY=none` sends mail and credentials in clear text. Use it only for a local relay.

## Development

The tests need `bats`, `shellcheck`, `python3` and `jq`; GNU `parallel` is optional and speeds them up. They use a mock `/proc` and a local mock HTTP/SMTP server, so no real alert is ever sent.

```bash
make check
```

## License

[MIT](LICENSE)
