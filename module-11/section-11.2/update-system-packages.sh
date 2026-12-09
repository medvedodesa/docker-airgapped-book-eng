#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

NEXUS_URL="${NEXUS_URL:-http://nexus.internal:8081}"
LOG_FILE="/var/log/package-updates-$(date +%Y%m%d).log"
DRY_RUN="${DRY_RUN:-false}"
FINDINGS=0

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; ((FINDINGS++)); }
warn() { echo -e "${YELLOW}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }

[ "$(id -u)" -ne 0 ] && { echo -e "${RED}[ERROR]${NC} Must run as root"; exit 1; }

log "=== System Package Update from Internal Nexus Mirror ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Nexus: $NEXUS_URL | Dry-run: $DRY_RUN"

# Check 1: Verify Nexus mirror is available
log ""
log "--- Mirror Availability Check ---"
HTTP_CODE=$(curl -sk -o /dev/null -w "%{http_code}" --max-time 5 "$NEXUS_URL" 2>/dev/null || echo "000")
if [[ "$HTTP_CODE" =~ ^2 ]]; then
  echo -e "$PASS Nexus mirror: reachable ($HTTP_CODE)"
else
  fail "Nexus mirror unreachable: $NEXUS_URL (HTTP $HTTP_CODE)"
  fail "Cannot proceed — internal mirror must be available for air-gapped updates"
  exit 1
fi

# Check 2: Verify no external repository URLs configured
log ""
log "--- Repository Source Verification ---"
OS_ID=$(. /etc/os-release 2>/dev/null && echo "$ID" || echo "unknown")

if [[ "$OS_ID" =~ ^(ubuntu|debian)$ ]]; then
  EXTERNAL_REPOS=$(grep -r "ubuntu.com\|debian.org\|packages.cloud.google.com\|download.docker.com" \
    /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -v "^#" || true)
  if [ -n "$EXTERNAL_REPOS" ]; then
    fail "External repository URLs found — must use internal Nexus mirror only:"
    echo "$EXTERNAL_REPOS" | head -5 | tee -a "$LOG_FILE"
    warn "Fix: replace external URLs with $NEXUS_URL/repository/apt-proxy/"
    exit 1
  fi
  echo -e "$PASS No external apt repository URLs"

  log ""
  log "--- Package Update ---"
  if [ "$DRY_RUN" = "true" ]; then
    log "[DRY-RUN] Would run: apt-get update && apt-get upgrade -y"
    apt-get update 2>&1 | tail -5 | tee -a "$LOG_FILE"
    apt-get upgrade --dry-run 2>/dev/null | grep "^Inst\|upgraded" | tee -a "$LOG_FILE"
  else
    apt-get update 2>&1 | tail -5 | tee -a "$LOG_FILE"
    DEBIAN_FRONTEND=noninteractive apt-get upgrade -y 2>&1 | \
      grep -E "upgraded|newly installed|to remove|not upgraded" | tee -a "$LOG_FILE"
    echo -e "$PASS apt upgrade complete"
  fi

elif [[ "$OS_ID" =~ ^(rhel|centos|rocky|almalinux)$ ]]; then
  EXTERNAL_REPOS=$(grep -r "mirrorlist.centos.org\|baseurl=http://.*\.com\|baseurl=https://.*\.com" \
    /etc/yum.repos.d/ 2>/dev/null | grep -v "^#\|nexus\|internal" || true)
  if [ -n "$EXTERNAL_REPOS" ]; then
    fail "External yum repository URLs found:"
    echo "$EXTERNAL_REPOS" | head -5 | tee -a "$LOG_FILE"
    exit 1
  fi
  echo -e "$PASS No external yum repository URLs"

  log ""
  log "--- Package Update ---"
  if [ "$DRY_RUN" = "true" ]; then
    dnf check-update --quiet 2>/dev/null | tee -a "$LOG_FILE" || true
  else
    dnf update -y --quiet 2>&1 | tail -10 | tee -a "$LOG_FILE"
    echo -e "$PASS dnf update complete"
  fi
fi

# Log result
END_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)
log ""
log "=== Update Summary ==="
log "Finished: $END_TIME | Host: $(hostname)"
log "OS: $(uname -r)"
[ -f /etc/os-release ] && log "Distro: $(. /etc/os-release && echo "$PRETTY_NAME")"
log "Log: $LOG_FILE"

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) PKG_UPDATE_COMPLETE host=$(hostname) nexus=$NEXUS_URL dry_run=$DRY_RUN" \
  >> /var/log/package-update-history.log 2>/dev/null || true

[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
