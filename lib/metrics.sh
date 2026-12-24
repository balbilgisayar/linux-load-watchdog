# shellcheck shell=bash
# Metric collection. External commands run under `timeout` because an
# overloaded host is exactly where they tend to hang.

# Sets LOAD_1, LOAD_5, LOAD_15, LOAD_VALUE (the evaluated one) and LEVEL.
metrics_read_load() {
  local rest value
  if ! { read -r LOAD_1 LOAD_5 LOAD_15 rest <"$PROC_ROOT/loadavg"; } 2>/dev/null ||
    ! is_load "$LOAD_1" || ! is_load "$LOAD_5" || ! is_load "$LOAD_15"; then
    log error "cannot read load averages from $PROC_ROOT/loadavg"
    return 1
  fi

  case "$LOAD_WINDOW" in
    1m) LOAD_VALUE="$LOAD_1" ;;
    5m) LOAD_VALUE="$LOAD_5" ;;
    15m) LOAD_VALUE="$LOAD_15" ;;
    max)
      LOAD_VALUE="$LOAD_1"
      for value in "$LOAD_5" "$LOAD_15"; do
        (($(to_centi "$value") <= $(to_centi "$LOAD_VALUE"))) || LOAD_VALUE="$value"
      done
      ;;
  esac

  if (($(to_centi "$LOAD_VALUE") >= $(to_centi "$CRITICAL_LOAD"))); then
    LEVEL=critical
  elif (($(to_centi "$LOAD_VALUE") >= $(to_centi "$WARNING_LOAD"))); then
    LEVEL=warning
  else
    LEVEL=ok
  fi
}

metrics_memory() {
  awk '
    { kb[$1] = $2 }
    END {
      total = kb["MemTotal:"]
      if (total <= 0) exit 1
      avail = ("MemAvailable:" in kb) ? kb["MemAvailable:"] : kb["MemFree:"] + kb["Buffers:"] + kb["Cached:"]
      printf "Memory: %d%% used (%d of %d MiB)\n", (total - avail) * 100 / total, (total - avail) / 1024, total / 1024
      swap = kb["SwapTotal:"]
      used = swap - kb["SwapFree:"]
      if (swap > 0)
        printf "Swap:   %d%% used (%d of %d MiB)\n", used * 100 / swap, used / 1024, swap / 1024
      else
        print "Swap:   none"
    }' "$PROC_ROOT/meminfo" 2>/dev/null || printf 'Memory: unavailable\n'
}

# Local filesystems only: a dead network mount would block df.
metrics_disk() {
  timeout 10 df -Plh -x tmpfs -x devtmpfs -x squashfs 2>/dev/null
}

# metrics_processes SORT_KEY. Reports the command name only, because full
# command lines often contain credentials.
metrics_processes() {
  timeout 10 ps -eo pid,user:16,stat,pcpu,pmem,etime,comm --sort="-$1" 2>/dev/null |
    awk -v n="$TOP_PROCESSES" 'NR == 1 || ($7 != "ps" && shown++ < n)'
}

# Sets SNAPSHOT (full text) and SUMMARY (one-line memory/disk digest for SMS).
metrics_snapshot() {
  local memory disk by_cpu by_mem cores uptime rest fullest
  memory="$(metrics_memory)"
  disk="$(metrics_disk)" || disk="${disk:-unavailable}"
  by_cpu="$(metrics_processes pcpu)" || by_cpu="${by_cpu:-unavailable}"
  by_mem="$(metrics_processes pmem)" || by_mem="${by_mem:-unavailable}"
  cores="$(nproc 2>/dev/null)" || cores="unknown"
  { read -r uptime rest <"$PROC_ROOT/uptime"; } 2>/dev/null || uptime=""
  uptime="${uptime%%.*}"
  if [[ "$uptime" =~ ^[0-9]+$ ]]; then
    uptime="$(format_duration "$uptime")"
  else
    uptime="unknown"
  fi

  SUMMARY=""
  [[ "$memory" =~ ^Memory:\ ([0-9]+%) ]] && SUMMARY="mem ${BASH_REMATCH[1]}"
  fullest="$(awk 'NR > 1 && $5 + 0 >= max + 0 { max = $5; mount = $6 }
    END { if (mount != "") printf "disk %s %s", mount, max }' <<<"$disk")"
  SUMMARY+="${SUMMARY:+${fullest:+, }}$fullest"

  # Process names are arbitrary bytes; keep the report printable ASCII.
  SNAPSHOT="$(
    tr -c '\t\n -~' '?' <<REPORT
Load average: $LOAD_1 (1m)  $LOAD_5 (5m)  $LOAD_15 (15m)
CPU cores: $cores    Uptime: $uptime
$memory

Disk usage
$disk

Top processes by CPU (average over process lifetime; STAT D = blocked on I/O)
$by_cpu

Top processes by memory
$by_mem
REPORT
  )"
}
