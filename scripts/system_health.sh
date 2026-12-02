#!/usr/bin/env bash
set -euo pipefail

LC_ALL=C

CPU_WARN=80
CPU_CRIT=95
CPU_CRIT_SET=false
MEM_WARN=85
MEM_CRIT=95
MEM_CRIT_SET=false
DISK_WARN=80
DISK_CRIT=95
DISK_CRIT_SET=false
JSON_OUTPUT=false
LOG_FILE="./health_log.txt"
MAX_LOG_BYTES=1048576
MAX_BACKUPS=5

usage() {
  cat <<'EOF'
Usage: system_health.sh [OPTIONS]

Collects CPU, memory, disk usage (all mounted filesystems), load average, and
top 5 processes by memory, logs a timestamped snapshot, rotates logs when the
size limit is reached, and exits with a monitoring-friendly status code.

Options:
  --cpu <pct>            CPU warning threshold % (default: 80)
  --cpu-crit <pct>       CPU critical threshold % (default: 95)
  --mem <pct>            Memory warning threshold % (default: 85)
  --mem-crit <pct>       Memory critical threshold % (default: 95)
  --disk <pct>           Disk warning threshold % (default: 80)
  --disk-crit <pct>      Disk critical threshold % (default: 95)
  --json                 Output structured JSON instead of plain text
  --log-file <path>      Log file path (default: ./health_log.txt)
  --max-log-bytes <n>    Rotate log when size >= n bytes (default: 1048576)
  --max-backups <n>      Number of rotated log files to retain (default: 5)
  -h, --help             Show this help message and exit

Exit Codes:
  0  Healthy (all metrics below warning thresholds)
  1  Warning (one or more metrics >= warning threshold)
  2  Critical (one or more metrics >= critical threshold)

Examples:
  ./system_health.sh --disk 80 --cpu 90 --mem 85
  ./system_health.sh --json --log-file /var/log/system_health/health_log.txt
EOF
}

die() {
  printf '[ERROR] %s\n' "$1" >&2
  exit 2
}

require_int() {
  local name="$1"
  local val="$2"
  local min="$3"
  local max="$4"
  if ! [[ "${val}" =~ ^[0-9]+$ ]] || [ "${val}" -lt "${min}" ] || [ "${val}" -gt "${max}" ]; then
    die "${name} must be an integer between ${min} and ${max} (got: '${val}')"
  fi
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --cpu)
        [ "$#" -ge 2 ] || die "--cpu requires a value"
        CPU_WARN="$2"
        shift 2
        ;;
      --cpu-crit)
        [ "$#" -ge 2 ] || die "--cpu-crit requires a value"
        CPU_CRIT="$2"
        CPU_CRIT_SET=true
        shift 2
        ;;
      --mem)
        [ "$#" -ge 2 ] || die "--mem requires a value"
        MEM_WARN="$2"
        shift 2
        ;;
      --mem-crit)
        [ "$#" -ge 2 ] || die "--mem-crit requires a value"
        MEM_CRIT="$2"
        MEM_CRIT_SET=true
        shift 2
        ;;
      --disk)
        [ "$#" -ge 2 ] || die "--disk requires a value"
        DISK_WARN="$2"
        shift 2
        ;;
      --disk-crit)
        [ "$#" -ge 2 ] || die "--disk-crit requires a value"
        DISK_CRIT="$2"
        DISK_CRIT_SET=true
        shift 2
        ;;
      --json)
        JSON_OUTPUT=true
        shift
        ;;
      --log-file)
        [ "$#" -ge 2 ] || die "--log-file requires a value"
        LOG_FILE="$2"
        shift 2
        ;;
      --max-log-bytes)
        [ "$#" -ge 2 ] || die "--max-log-bytes requires a value"
        MAX_LOG_BYTES="$2"
        shift 2
        ;;
      --max-backups)
        [ "$#" -ge 2 ] || die "--max-backups requires a value"
        MAX_BACKUPS="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done

  require_int "--cpu" "${CPU_WARN}" 0 100
  require_int "--cpu-crit" "${CPU_CRIT}" 0 100
  require_int "--mem" "${MEM_WARN}" 0 100
  require_int "--mem-crit" "${MEM_CRIT}" 0 100
  require_int "--disk" "${DISK_WARN}" 0 100
  require_int "--disk-crit" "${DISK_CRIT}" 0 100
  require_int "--max-log-bytes" "${MAX_LOG_BYTES}" 1 1073741824
  require_int "--max-backups" "${MAX_BACKUPS}" 1 100

  if [ "${CPU_CRIT_SET}" = false ] && [ "${CPU_WARN}" -gt "${CPU_CRIT}" ]; then
    CPU_CRIT=100
  fi
  if [ "${MEM_CRIT_SET}" = false ] && [ "${MEM_WARN}" -gt "${MEM_CRIT}" ]; then
    MEM_CRIT=100
  fi
  if [ "${DISK_CRIT_SET}" = false ] && [ "${DISK_WARN}" -gt "${DISK_CRIT}" ]; then
    DISK_CRIT=100
  fi

  [ "${CPU_WARN}" -le "${CPU_CRIT}" ] || die "--cpu (${CPU_WARN}) cannot exceed --cpu-crit (${CPU_CRIT})"
  [ "${MEM_WARN}" -le "${MEM_CRIT}" ] || die "--mem (${MEM_WARN}) cannot exceed --mem-crit (${MEM_CRIT})"
  [ "${DISK_WARN}" -le "${DISK_CRIT}" ] || die "--disk (${DISK_WARN}) cannot exceed --disk-crit (${DISK_CRIT})"
}

json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\t'/\\t}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\n'/\\n}"
  printf '%s' "${s}"
}

read_proc_stat() {
  awk '/^cpu / {
    total = $2 + $3 + $4 + $5 + $6 + $7 + $8 + $9
    idle = $5 + $6
    print total, idle
    exit
  }' /proc/stat
}

collect_cpu_pct() {
  local s1 s2 t1 i1 t2 i2
  s1="$(read_proc_stat)"
  sleep 0.5
  s2="$(read_proc_stat)"

  t1="${s1%% *}"
  i1="${s1##* }"
  t2="${s2%% *}"
  i2="${s2##* }"

  awk -v t1="${t1}" -v i1="${i1}" -v t2="${t2}" -v i2="${i2}" 'BEGIN {
    dt = t2 - t1
    di = i2 - i1
    if (dt <= 0) {
      print 0
    } else {
      printf "%d\n", int(((dt - di) * 100 / dt) + 0.5)
    }
  }'
}

collect_memory_stats() {
  awk '
    /^MemTotal:/     { total = $2 }
    /^MemAvailable:/ { avail = $2; has_avail = 1 }
    /^MemFree:/      { free = $2 }
    /^Buffers:/      { buffers = $2 }
    /^Cached:/       { cached = $2 }
    END {
      if (!has_avail) {
        avail = free + buffers + cached
      }
      if (total <= 0) {
        print "0 0 0"
        exit
      }
      used = total - avail
      if (used < 0) used = 0
      pct = int((used * 100 / total) + 0.5)
      printf "%d %d %d\n", pct, int(used / 1024), int(total / 1024)
    }
  ' /proc/meminfo
}

collect_disks() {
  local raw
  if raw="$(df -P -T -x tmpfs -x devtmpfs -x squashfs -x overlay -x nsfs -x proc -x sysfs -x cgroup2 2>/dev/null)"; then
    :
  else
    raw="$(df -P)"
  fi

  local parsed
  parsed="$(printf '%s\n' "${raw}" | awk 'NR > 1 && NF >= 6 {
    mount = $NF
    pct = $(NF - 1)
    gsub(/%/, "", pct)
    if (pct ~ /^[0-9]+$/) {
      if (NF >= 7) {
        fstype = $2
        size_mb = int($3 / 1024)
        used_mb = int($4 / 1024)
        avail_mb = int($5 / 1024)
      } else {
        fstype = "unknown"
        size_mb = int($2 / 1024)
        used_mb = int($3 / 1024)
        avail_mb = int($4 / 1024)
      }
      printf "%s|%s|%d|%d|%d|%d\n", mount, fstype, size_mb, used_mb, avail_mb, pct
    }
  }')"

  if [ -z "${parsed}" ]; then
    df -P / | awk 'NR > 1 {
      mount = $NF
      pct = $(NF - 1)
      gsub(/%/, "", pct)
      printf "%s|root|%d|%d|%d|%d\n", mount, int($2 / 1024), int($3 / 1024), int($4 / 1024), pct
    }'
  else
    printf '%s\n' "${parsed}"
  fi
}

collect_top_processes() {
  if command -v ps >/dev/null 2>&1; then
    ps -eo pid,comm,%mem,rss --sort=-%mem 2>/dev/null \
      | awk 'NR > 1 && NF >= 4 {
          printf "%s|%s|%s|%d\n", $1, $2, $3, int($4 / 1024)
        }' \
      | head -n 5 || true
    return 0
  fi

  local total_kb
  total_kb="$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo)"
  [ -n "${total_kb}" ] && [ "${total_kb}" -gt 0 ] || return 0

  awk -v total_kb="${total_kb}" '
    FNR == 1 {
      if (pid != "" && rss > 0) {
        printf "%s|%s|%.1f|%d|%d\n", pid, name, (rss * 100.0) / total_kb, int(rss / 1024), rss
      }
      pid = FILENAME
      sub(/^\/proc\//, "", pid)
      sub(/\/status$/, "", pid)
      name = "unknown"
      rss = 0
    }
    /^Name:/  { name = $2 }
    /^VmRSS:/ { rss = $2 }
    END {
      if (pid != "" && rss > 0) {
        printf "%s|%s|%.1f|%d|%d\n", pid, name, (rss * 100.0) / total_kb, int(rss / 1024), rss
      }
    }
  ' /proc/[0-9]*/status 2>/dev/null \
    | sort -t'|' -k5 -rn \
    | head -n 5 \
    | cut -d'|' -f1-4 || true
}

rotate_logs_if_needed() {
  local log_dir
  log_dir="$(dirname "${LOG_FILE}")"
  mkdir -p "${log_dir}"

  [ -f "${LOG_FILE}" ] || return 0

  local size
  size="$(wc -c < "${LOG_FILE}" | tr -d '[:space:]')"
  if [ "${size}" -lt "${MAX_LOG_BYTES}" ]; then
    return 0
  fi

  local i next
  for ((i = MAX_BACKUPS - 1; i >= 1; i--)); do
    next=$((i + 1))
    if [ -f "${LOG_FILE}.${i}" ]; then
      mv -f "${LOG_FILE}.${i}" "${LOG_FILE}.${next}"
    fi
  done
  mv -f "${LOG_FILE}" "${LOG_FILE}.1"
}

main() {
  parse_args "$@"

  local timestamp hostname_val cpu_pct mem_stats mem_pct mem_used_mb mem_total_mb
  local load_line load1 load5 load15
  local disks_raw procs_raw

  timestamp="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  hostname_val="$(hostname 2>/dev/null || uname -n)"
  cpu_pct="$(collect_cpu_pct)"
  mem_stats="$(collect_memory_stats)"
  read -r mem_pct mem_used_mb mem_total_mb <<< "${mem_stats}"
  load_line="$(cat /proc/loadavg)"
  read -r load1 load5 load15 _ <<< "${load_line}"
  disks_raw="$(collect_disks)"
  procs_raw="$(collect_top_processes)"

  local exit_code=0
  local -a alerts=()

  if [ "${cpu_pct}" -ge "${CPU_CRIT}" ]; then
    exit_code=2
    alerts+=("[CRITICAL] CPU usage ${cpu_pct}% >= critical threshold ${CPU_CRIT}%")
  elif [ "${cpu_pct}" -ge "${CPU_WARN}" ]; then
    [ "${exit_code}" -lt 1 ] && exit_code=1
    alerts+=("[WARNING] CPU usage ${cpu_pct}% >= warning threshold ${CPU_WARN}%")
  fi

  if [ "${mem_pct}" -ge "${MEM_CRIT}" ]; then
    exit_code=2
    alerts+=("[CRITICAL] Memory usage ${mem_pct}% (${mem_used_mb}/${mem_total_mb} MiB) >= critical threshold ${MEM_CRIT}%")
  elif [ "${mem_pct}" -ge "${MEM_WARN}" ]; then
    [ "${exit_code}" -lt 1 ] && exit_code=1
    alerts+=("[WARNING] Memory usage ${mem_pct}% (${mem_used_mb}/${mem_total_mb} MiB) >= warning threshold ${MEM_WARN}%")
  fi

  local disk_mount disk_fs disk_size disk_used disk_avail disk_pct
  while IFS='|' read -r disk_mount disk_fs disk_size disk_used disk_avail disk_pct; do
    [ -n "${disk_mount}" ] || continue
    if [ "${disk_pct}" -ge "${DISK_CRIT}" ]; then
      exit_code=2
      alerts+=("[CRITICAL] Disk usage on ${disk_mount} (${disk_fs}) is ${disk_pct}% >= critical threshold ${DISK_CRIT}%")
    elif [ "${disk_pct}" -ge "${DISK_WARN}" ]; then
      [ "${exit_code}" -lt 1 ] && exit_code=1
      alerts+=("[WARNING] Disk usage on ${disk_mount} (${disk_fs}) is ${disk_pct}% >= warning threshold ${DISK_WARN}%")
    fi
  done <<< "${disks_raw}"

  local status_label="healthy"
  if [ "${exit_code}" -eq 1 ]; then
    status_label="warning"
  elif [ "${exit_code}" -eq 2 ]; then
    status_label="critical"
  fi

  rotate_logs_if_needed

  if [ "${JSON_OUTPUT}" = true ]; then
    local disks_json="" first=true
    while IFS='|' read -r disk_mount disk_fs disk_size disk_used disk_avail disk_pct; do
      [ -n "${disk_mount}" ] || continue
      if [ "${first}" = true ]; then
        first=false
      else
        disks_json+=","
      fi
      disks_json+="{\"mount\":\"$(json_escape "${disk_mount}")\",\"fstype\":\"$(json_escape "${disk_fs}")\",\"size_mb\":${disk_size},\"used_mb\":${disk_used},\"avail_mb\":${disk_avail},\"use_pct\":${disk_pct}}"
    done <<< "${disks_raw}"

    local procs_json="" pid comm pmem prss_mb
    first=true
    while IFS='|' read -r pid comm pmem prss_mb; do
      [ -n "${pid}" ] || continue
      if [ "${first}" = true ]; then
        first=false
      else
        procs_json+=","
      fi
      procs_json+="{\"pid\":${pid},\"command\":\"$(json_escape "${comm}")\",\"mem_pct\":${pmem},\"rss_mb\":${prss_mb}}"
    done <<< "${procs_raw}"

    local alerts_json="" a
    first=true
    if [ "${#alerts[@]}" -gt 0 ]; then
      for a in "${alerts[@]}"; do
        if [ "${first}" = true ]; then
          first=false
        else
          alerts_json+=","
        fi
        alerts_json+="\"$(json_escape "${a}")\""
        printf '%s\n' "${a}" >&2
      done
    fi

    local json_line
    json_line="{\"timestamp\":\"${timestamp}\",\"hostname\":\"$(json_escape "${hostname_val}")\",\"status\":\"${status_label}\",\"exit_code\":${exit_code},\"cpu_pct\":${cpu_pct},\"memory\":{\"use_pct\":${mem_pct},\"used_mb\":${mem_used_mb},\"total_mb\":${mem_total_mb}},\"load_average\":{\"1m\":${load1},\"5m\":${load5},\"15m\":${load15}},\"disks\":[${disks_json}],\"top_processes\":[${procs_json}],\"alerts\":[${alerts_json}]}"

    printf '%s\n' "${json_line}" >> "${LOG_FILE}"
    printf '%s\n' "${json_line}"
  else
    local text_entry
    text_entry="=== System Health Check [${timestamp}] host=${hostname_val} status=${status_label} ===
CPU Usage     : ${cpu_pct}% (warn=${CPU_WARN}%, crit=${CPU_CRIT}%)
Memory Usage  : ${mem_pct}% (${mem_used_mb}/${mem_total_mb} MiB, warn=${MEM_WARN}%, crit=${MEM_CRIT}%)
Load Average  : ${load1} (1m), ${load5} (5m), ${load15} (15m)
Disk Usage    :"
    while IFS='|' read -r disk_mount disk_fs disk_size disk_used disk_avail disk_pct; do
      [ -n "${disk_mount}" ] || continue
      text_entry+=$'\n'"  - ${disk_mount} (${disk_fs}): ${disk_pct}% used (${disk_used}/${disk_size} MiB, avail=${disk_avail} MiB)"
    done <<< "${disks_raw}"

    text_entry+=$'\n'"Top 5 Processes by Memory:"
    while IFS='|' read -r pid comm pmem prss_mb; do
      [ -n "${pid}" ] || continue
      text_entry+=$'\n'"  - PID=${pid} CMD=${comm} MEM=${pmem}% RSS=${prss_mb}MiB"
    done <<< "${procs_raw}"

    if [ "${#alerts[@]}" -gt 0 ]; then
      text_entry+=$'\n'"Alerts:"
      for a in "${alerts[@]}"; do
        text_entry+=$'\n'"  ${a}"
      done
    fi

    printf '%s\n\n' "${text_entry}" >> "${LOG_FILE}"
    printf '%s\n' "${text_entry}"
  fi

  exit "${exit_code}"
}

main "$@"
