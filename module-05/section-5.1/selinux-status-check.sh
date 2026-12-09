#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HOSTS_FILE="${1:-}"
FINDINGS=0

log() { echo -e "$1"; }

check_host_selinux() {
  local host="$1"
  local is_remote="${2:-false}"
  local prefix=""; [ "$is_remote" = "true" ] && prefix="[$host] "

  if [ "$is_remote" = "true" ]; then
    SELINUX=$(ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$host" "getenforce 2>/dev/null || echo unavailable" 2>/dev/null || echo "ssh_failed")
  else
    SELINUX=$(getenforce 2>/dev/null || echo "unavailable")
  fi

  case "$SELINUX" in
    "Enforcing")
      log "$PASS ${prefix}SELinux: Enforcing"
      ;;
    "Permissive")
      log "$WARN ${prefix}SELinux: Permissive — must be Enforcing on RHEL production hosts"
      ((FINDINGS++))
      ;;
    "Disabled"|"disabled")
      log "$FAIL ${prefix}SELinux: Disabled — FISMA High requires Enforcing (DISA STIG requirement)"
      ((FINDINGS++))
      ;;
    "ssh_failed")
      log "$WARN ${prefix}Cannot SSH to host — skipping"
      ;;
    "unavailable")
      # Check AppArmor on Ubuntu
      if [ "$is_remote" = "true" ]; then
        AA=$(ssh -o BatchMode=yes "root@$host" "aa-status --enabled 2>/dev/null && echo yes || echo no" 2>/dev/null || echo "unknown")
      else
        AA=$(aa-status --enabled 2>/dev/null && echo "yes" || echo "no")
      fi
      if [ "$AA" = "yes" ]; then
        log "$PASS ${prefix}AppArmor: enabled"
      else
        log "$WARN ${prefix}Neither SELinux nor AppArmor active"
        ((FINDINGS++))
      fi
      ;;
    *)
      log "$WARN ${prefix}SELinux status: $SELINUX"
      ;;
  esac

  # Check Docker daemon uses SELinux
  if [ "$is_remote" = "false" ]; then
    if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
      if docker info --format '{{.SecurityOptions}}' 2>/dev/null | grep -q "selinux"; then
        log "$PASS ${prefix}Docker SELinux integration: enabled"
      else
        log "$WARN ${prefix}Docker daemon: SELinux integration not enabled (add --selinux-enabled to daemon.json)"
        ((FINDINGS++))
      fi

      # Check running containers have SELinux label
      UNLABELED=$(docker ps -q 2>/dev/null | xargs -r docker inspect \
        --format '{{.Name}} {{.HostConfig.SecurityOpt}}' 2>/dev/null | \
        grep -v "label:level\|label:type" | grep -v "^\s*$" || true)
      if [ -n "$UNLABELED" ]; then
        log "$WARN ${prefix}Containers without explicit SELinux label:"
        echo "$UNLABELED"
      fi
    fi
  fi
}

log "=== SELinux / AppArmor Status Check ==="
log "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

if [ -n "$HOSTS_FILE" ] && [ -f "$HOSTS_FILE" ]; then
  log "--- Multi-Host Check ---"
  while IFS= read -r host; do
    host="${host%%#*}"; host="${host// /}"
    [ -z "$host" ] && continue
    check_host_selinux "$host" "true"
  done < "$HOSTS_FILE"
else
  log "--- Local Host: $(hostname) ---"
  check_host_selinux "localhost" "false"
fi

log ""
log "=== Summary ==="
log "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
