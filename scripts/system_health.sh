#!/usr/bin/env bash
# Collect host health, log it, and exit with a monitoring-friendly status.
set -euo pipefail

CPU_WARN=90
MEM_WARN=85
DISK_WARN=80
CRIT=95
LOG_FILE="health_log.txt"
MAX_BYTES=1048576
KEEP=5
JSON=0

usage() {
  cat <<USAGE
Usage: system_health.sh [options]

  --cpu N        CPU warning threshold in percent (default ${CPU_WARN})
  --mem N        memory warning threshold in percent (default ${MEM_WARN})
  --disk N       disk warning threshold in percent (default ${DISK_WARN})
  --crit N       critical threshold for any of the three (default ${CRIT})
  --json         print and log one JSON object per run
  --log FILE     log file (default ${LOG_FILE})
  --max-size N   rotate when the log reaches N bytes (default ${MAX_BYTES})
  --keep N       number of rotated logs to keep (default ${KEEP})
  -h, --help     show this help

Exit codes: 0 healthy, 1 warning, 2 critical, 3 script or usage error
USAGE
}

die() {
  echo "system_health.sh: $*" >&2
  exit 3
}

# A crash must not look like a "warning" (exit 1) to a monitoring tool.
trap 'die "failed at line ${LINENO}"' ERR

need_number() {
  [[ "${2:-}" =~ ^[0-9]+$ ]] || die "$1 needs a whole number"
}

while (($#)); do
  case "$1" in
    --cpu) need_number "$1" "${2:-}"; CPU_WARN=$2; shift 2 ;;
    --mem) need_number "$1" "${2:-}"; MEM_WARN=$2; shift 2 ;;
    --disk) need_number "$1" "${2:-}"; DISK_WARN=$2; shift 2 ;;
    --crit) need_number "$1" "${2:-}"; CRIT=$2; shift 2 ;;
    --max-size) need_number "$1" "${2:-}"; MAX_BYTES=$2; shift 2 ;;
    --keep) need_number "$1" "${2:-}"; KEEP=$2; shift 2 ;;
    --log) [[ -n "${2:-}" ]] || die "--log needs a file name"; LOG_FILE=$2; shift 2 ;;
    --json) JSON=1; shift ;;
    -h | --help) usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

# Busy share of all CPUs over one second, from /proc/stat.
cpu_percent() {
  local -a a b
  local i total=0 idle
  read -r -a a </proc/stat
  sleep 1
  read -r -a b </proc/stat
  for i in {1..8}; do
    total=$((total + b[i] - a[i]))
  done
  idle=$((b[4] + b[5] - a[4] - a[5]))
  echo $(((100 * (total - idle)) / (total > 0 ? total : 1)))
}

mem_percent() {
  awk '/^MemTotal:/ {t=$2} /^MemAvailable:/ {a=$2} END {printf "%d", (t-a)*100/t}' /proc/meminfo
}

# One "percent<TAB>mountpoint" line per real filesystem.
disk_usage() {
  df -PT -x tmpfs -x devtmpfs -x squashfs 2>/dev/null |
    awk 'NR > 1 {
      pct = $6; sub(/%/, "", pct)
      mount = $7; for (i = 8; i <= NF; i++) mount = mount " " $i
      if (pct ~ /^[0-9]+$/) printf "%s\t%s\n", pct, mount
    }'
}

# "pid<TAB>percent<TAB>command" for the five largest processes by memory.
top_processes() {
  ps -eo pid=,pmem=,comm= --sort=-pmem |
    awk 'NR <= 5 {
      name = $3; for (i = 4; i <= NF; i++) name = name " " $i
      printf "%s\t%s\t%s\n", $1, $2, name
    }'
}

json_escape() {
  local s=${1//\\/\\\\}
  s=${s//\"/\\\"}
  printf '%s' "$s"
}

STATUS=0
WARNINGS=()

check() {
  local label=$1 value=$2 warn=$3
  if ((value > CRIT)); then
    STATUS=2
    WARNINGS+=("${label} is ${value}% (critical above ${CRIT}%)")
  elif ((value > warn)); then
    if ((STATUS < 1)); then STATUS=1; fi
    WARNINGS+=("${label} is ${value}% (threshold ${warn}%)")
  fi
}

rotate_log() {
  [[ -f "$LOG_FILE" ]] || return 0
  (($(wc -c <"$LOG_FILE") >= MAX_BYTES)) || return 0
  if ((KEEP == 0)); then
    : >"$LOG_FILE"
    return 0
  fi
  local i
  for ((i = KEEP - 1; i >= 1; i--)); do
    if [[ -f "${LOG_FILE}.${i}" ]]; then
      mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.$((i + 1))"
    fi
  done
  mv -f "$LOG_FILE" "${LOG_FILE}.1"
}

cpu=$(cpu_percent)
mem=$(mem_percent)
disks=$(disk_usage)
procs=$(top_processes)
read -r load1 load5 load15 _ </proc/loadavg
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
host=$(uname -n)

check "CPU" "$cpu" "$CPU_WARN"
check "Memory" "$mem" "$MEM_WARN"
while IFS=$'\t' read -r pct mount; do
  [[ -n "$pct" ]] && check "Disk ${mount}" "$pct" "$DISK_WARN"
done <<<"$disks"

report_json() {
  local sep="" pct mount pid share name w
  printf '{"timestamp":"%s","host":"%s","status":%d,' "$now" "$(json_escape "$host")" "$STATUS"
  printf '"cpu_percent":%d,"memory_percent":%d,' "$cpu" "$mem"
  printf '"load":[%s,%s,%s],"disks":[' "$load1" "$load5" "$load15"
  while IFS=$'\t' read -r pct mount; do
    [[ -n "$pct" ]] || continue
    printf '%s{"mount":"%s","percent":%d}' "$sep" "$(json_escape "$mount")" "$pct"
    sep=","
  done <<<"$disks"
  printf '],"top_processes":['
  sep=""
  while IFS=$'\t' read -r pid share name; do
    [[ -n "$pid" ]] || continue
    printf '%s{"pid":%d,"memory_percent":%s,"command":"%s"}' \
      "$sep" "$pid" "$share" "$(json_escape "$name")"
    sep=","
  done <<<"$procs"
  printf '],"warnings":['
  sep=""
  for w in "${WARNINGS[@]+"${WARNINGS[@]}"}"; do
    printf '%s"%s"' "$sep" "$(json_escape "$w")"
    sep=","
  done
  printf ']}\n'
}

report_text() {
  echo "=== ${now} ${host} (status ${STATUS}) ==="
  echo "CPU: ${cpu}%  Memory: ${mem}%  Load: ${load1} ${load5} ${load15}"
  echo "Disk usage:"
  awk -F'\t' 'NF {printf "  %3s%%  %s\n", $1, $2}' <<<"$disks"
  echo "Top 5 processes by memory (PID, %MEM, command):"
  awk -F'\t' 'NF {printf "  %-8s %5s  %s\n", $1, $2, $3}' <<<"$procs"
  local w
  for w in "${WARNINGS[@]+"${WARNINGS[@]}"}"; do
    echo "[WARNING] ${w}"
  done
}

if ((JSON)); then
  report=$(report_json)
  # Keep stdout pure JSON; warnings also go to stderr.
  for w in "${WARNINGS[@]+"${WARNINGS[@]}"}"; do
    echo "[WARNING] ${w}" >&2
  done
else
  report=$(report_text)
fi

rotate_log
printf '%s\n' "$report" >>"$LOG_FILE"
printf '%s\n' "$report"
exit "$STATUS"
