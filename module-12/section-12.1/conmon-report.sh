#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; BLUE='\033[0;34m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

REPORT_DIR="${REPORT_DIR:-/var/log/conmon}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
PROMETHEUS_URL="${PROMETHEUS_URL:-http://prometheus.internal:9090}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/airgap}"
TRIVY_DB_DIR="${TRIVY_DB_DIR:-/var/lib/trivy}"
MONTH="${MONTH:-$(date +%Y-%m)}"

mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/conmon-${MONTH}.txt"

log()     { echo -e "$1" | tee -a "$REPORT"; }
section() { log ""; log "${BLUE}══════════════════════════════════════════${NC}"; log "${BLUE}  $1${NC}"; log "${BLUE}══════════════════════════════════════════${NC}"; }

PASS_COUNT=0; WARN_COUNT=0; FAIL_COUNT=0

record_pass() { log "$PASS $1"; ((PASS_COUNT++)); }
record_warn() { log "$WARN $1"; ((WARN_COUNT++)); }
record_fail() { log "$FAIL $1"; ((FAIL_COUNT++)); }

{
  echo "╔══════════════════════════════════════════════════════════╗"
  echo "║        CONTINUOUS MONITORING (ConMon) MONTHLY REPORT     ║"
  echo "╚══════════════════════════════════════════════════════════╝"
  echo "Period:     $MONTH"
  echo "Generated:  $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "System:     $(hostname)"
  echo "Purpose:    FISMA/FedRAMP POA&M and ATO maintenance"
} | tee "$REPORT"

# SECTION 1: Vulnerability Scan Results
section "1. Vulnerability Scan Results (Images)"
HARBOR_PASS="${HARBOR_PASSWORD:-}"
if [ -n "$HARBOR_PASS" ]; then
  API="https://$HARBOR_HOST/api/v2.0"
  AUTH="-u $HARBOR_USER:$HARBOR_PASS"

  SCAN_STATS=$(curl -sk $AUTH "$API/projects?page_size=100" 2>/dev/null | python3 -c "
import json,sys
projects=json.load(sys.stdin)
total=0; scanned=0; critical=0; high=0
for p in projects:
    name=p.get('name','')
    total+=p.get('repo_count',0)
print(f'projects={len(projects)} repos={total}')
" 2>/dev/null || echo "unavailable")

  log "Harbor stats: $SCAN_STATS"

  # Check for critical CVE findings
  CRITICAL_IMAGES=$(curl -sk $AUTH "$API/projects?page_size=100" 2>/dev/null | python3 -c "
import json,sys
projects=json.load(sys.stdin)
for p in projects:
    crit=p.get('metadata',{}).get('severity','')
    if crit and 'critical' in crit.lower():
        print(f'{p[\"name\"]}: critical policy active')
" 2>/dev/null || echo "")
  if [ -n "$CRITICAL_IMAGES" ]; then
    record_pass "Harbor critical CVE block policy: active"
  else
    record_warn "Cannot verify Harbor CVE block policy status"
  fi
else
  record_warn "HARBOR_PASSWORD not set — skipping Harbor scan results"
fi

# Check Trivy DB age
TRIVY_DB_AGE_DAYS=-1
METADATA=$(find "$TRIVY_DB_DIR" -name "metadata.json" 2>/dev/null | head -1 || echo "")
if [ -f "$METADATA" ]; then
  DB_UPDATED=$(python3 -c "import json; d=json.load(open('$METADATA')); print(d.get('UpdatedAt',''))" 2>/dev/null || echo "")
  if [ -n "$DB_UPDATED" ]; then
    DB_EPOCH=$(date -d "${DB_UPDATED%%.*}" +%s 2>/dev/null || echo "0")
    TRIVY_DB_AGE_DAYS=$(( ($(date +%s) - DB_EPOCH) / 86400 ))
  fi
fi

if [ "$TRIVY_DB_AGE_DAYS" -ge 0 ] && [ "$TRIVY_DB_AGE_DAYS" -le 30 ]; then
  record_pass "Trivy DB: ${TRIVY_DB_AGE_DAYS} days old (≤30d requirement)"
elif [ "$TRIVY_DB_AGE_DAYS" -gt 30 ]; then
  record_fail "Trivy DB: ${TRIVY_DB_AGE_DAYS} days old — exceeds 30d requirement"
else
  record_warn "Trivy DB: age unknown"
fi

# SECTION 2: Backup Status
section "2. Backup Status"
LATEST_BACKUP=$(find "$BACKUP_DIR" -name "backup.log" 2>/dev/null | \
  xargs -r stat -c '%Y %n' 2>/dev/null | sort -rn | head -1 | awk '{print $1}' || echo "0")
if [ "$LATEST_BACKUP" != "0" ]; then
  AGE_HOURS=$(( ( $(date +%s) - LATEST_BACKUP ) / 3600 ))
  AGE_DAYS=$(( AGE_HOURS / 24 ))
  if [ "$AGE_HOURS" -le 26 ]; then
    record_pass "Daily backup: last completed ${AGE_HOURS}h ago"
  else
    record_fail "Daily backup: last completed ${AGE_DAYS}d ago — exceeds 24h threshold"
  fi

  # Count backup sets in the month
  BACKUP_COUNT=$(find "$BACKUP_DIR" -maxdepth 1 -type d \
    -newer "$(date -d "$MONTH-01" +%Y%m%d 2>/dev/null || echo "2024-01-01")" \
    2>/dev/null | wc -l || echo "?")
  log "Backup sets this period: $BACKUP_COUNT"
else
  record_fail "No backup logs found in $BACKUP_DIR"
fi

# Vault snapshot
VAULT_SNAP=$(find "$BACKUP_DIR" -name "vault-raft*.snap" 2>/dev/null | sort | tail -1 || echo "")
if [ -n "$VAULT_SNAP" ]; then
  SNAP_AGE=$(( ( $(date +%s) - $(stat -c %Y "$VAULT_SNAP" 2>/dev/null || echo "0") ) / 3600 ))
  [ "$SNAP_AGE" -le 26 ] && record_pass "Vault snapshot: ${SNAP_AGE}h old" || \
    record_warn "Vault snapshot: ${SNAP_AGE}h old"
else
  record_warn "No Vault snapshot found"
fi

# SECTION 3: Patch Status
section "3. Patch / Update Status"
PATCH_LOG=$(find /var/log -name "package-update-history.log" 2>/dev/null | head -1 || echo "")
if [ -f "$PATCH_LOG" ]; then
  LAST_PATCH=$(tail -1 "$PATCH_LOG" | awk '{print $1}' || echo "unknown")
  PATCH_EPOCH=$(date -d "$LAST_PATCH" +%s 2>/dev/null || echo "0")
  PATCH_AGE_DAYS=$(( ( $(date +%s) - PATCH_EPOCH ) / 86400 ))
  if [ "$PATCH_AGE_DAYS" -le 30 ]; then
    record_pass "OS patch: last run ${PATCH_AGE_DAYS} days ago (≤30d)"
  else
    record_warn "OS patch: last run ${PATCH_AGE_DAYS} days ago — schedule update"
  fi
else
  record_warn "No patch history log found — run update-system-packages.sh"
fi

# Prometheus OS update metric
if curl -sk --max-time 5 "$PROMETHEUS_URL/-/healthy" &>/dev/null 2>&1; then
  LAST_DOCKER_UPDATE=$(curl -s "$PROMETHEUS_URL/api/v1/query" \
    --data-urlencode "query=docker_engine_info" 2>/dev/null | \
    python3 -c "
import json,sys
d=json.load(sys.stdin)
results=d.get('data',{}).get('result',[])
for r in results:
    print(r.get('metric',{}).get('server_version','?'))
    break
" 2>/dev/null || echo "unknown")
  log "Docker Engine version (from Prometheus): $LAST_DOCKER_UPDATE"
fi

# SECTION 4: Access Review Summary
section "4. Access Review Summary"
if [ -n "$HARBOR_PASS" ]; then
  API="https://$HARBOR_HOST/api/v2.0"
  USER_COUNT=$(curl -sk $AUTH "$API/users?page_size=100" 2>/dev/null | python3 -c "
import json,sys; u=json.load(sys.stdin); print(len(u) if isinstance(u,list) else '?')
" 2>/dev/null || echo "?")
  ADMIN_COUNT=$(curl -sk $AUTH "$API/users?page_size=100" 2>/dev/null | python3 -c "
import json,sys; u=json.load(sys.stdin)
admins=[x for x in u if isinstance(x,dict) and x.get('sysadmin_flag')]
print(len(admins))
" 2>/dev/null || echo "?")
  log "Harbor users: $USER_COUNT total, $ADMIN_COUNT sysadmin(s)"
  [ "${ADMIN_COUNT:-0}" -le 3 ] && record_pass "Harbor sysadmin count: $ADMIN_COUNT (≤3)" || \
    record_warn "Harbor sysadmin count: $ADMIN_COUNT — review for least privilege"
fi

# Robot accounts
if [ -n "$HARBOR_PASS" ]; then
  EXPIRED_ROBOTS=$(curl -sk $AUTH "https://$HARBOR_HOST/api/v2.0/robots?page_size=100" 2>/dev/null | \
    python3 -c "
import json,sys,time
robots=json.load(sys.stdin)
now=time.time()
expired=[r['name'] for r in (robots if isinstance(robots,list) else [])
         if r.get('expires_at',-1) not in (-1,0) and r.get('expires_at',0) < now]
print(len(expired))
" 2>/dev/null || echo "0")
  [ "${EXPIRED_ROBOTS:-0}" -eq 0 ] && record_pass "Robot accounts: no expired tokens" || \
    record_fail "Robot accounts: $EXPIRED_ROBOTS expired token(s) — revoke immediately"
fi

# SECTION 5: Certificate Expiry
section "5. Certificate Expiry Status"
CERT_DIRS=("/etc/harbor/certs" "/etc/vault.d/tls" "/etc/gitlab/ssl" "/etc/ssl/services")
EXPIRING_SOON=0
NOW_EPOCH=$(date +%s)
for dir in "${CERT_DIRS[@]}"; do
  [ -d "$dir" ] || continue
  while IFS= read -r cert; do
    EXPIRY=$(openssl x509 -noout -enddate -in "$cert" 2>/dev/null | cut -d= -f2 || echo "")
    [ -z "$EXPIRY" ] && continue
    EXP_EPOCH=$(date -d "$EXPIRY" +%s 2>/dev/null || echo "0")
    DAYS_LEFT=$(( (EXP_EPOCH - NOW_EPOCH) / 86400 ))
    if [ "$DAYS_LEFT" -le 7 ]; then
      record_fail "CRITICAL: $(basename "$cert"): expires in ${DAYS_LEFT} days"
      ((EXPIRING_SOON++))
    elif [ "$DAYS_LEFT" -le 30 ]; then
      record_warn "$(basename "$cert"): expires in ${DAYS_LEFT} days"
      ((EXPIRING_SOON++))
    else
      record_pass "$(basename "$cert"): valid ${DAYS_LEFT} days"
    fi
  done < <(find "$dir" -name "*.crt" -o -name "*.pem" 2>/dev/null | head -20)
done
[ "$EXPIRING_SOON" -eq 0 ] && log "All certificates: valid >30 days"

# Final Summary
{
  echo ""
  echo "╔══════════════════════════════════════════════════════════╗"
  echo "║                  ConMon Report Summary                   ║"
  echo "╚══════════════════════════════════════════════════════════╝"
  echo "Period:        $MONTH"
  echo "Checks PASS:   $PASS_COUNT"
  echo "Checks WARN:   $WARN_COUNT"
  echo "Checks FAIL:   $FAIL_COUNT"
  echo ""
  if [ "$FAIL_COUNT" -eq 0 ] && [ "$WARN_COUNT" -eq 0 ]; then
    echo "STATUS: GREEN — No open findings"
  elif [ "$FAIL_COUNT" -eq 0 ]; then
    echo "STATUS: YELLOW — $WARN_COUNT warning(s), no failures"
  else
    echo "STATUS: RED — $FAIL_COUNT failure(s) require POA&M entries"
  fi
  echo ""
  echo "Report: $REPORT"
  echo "Retain: 3 years (FISMA requirement for system security records)"
} | tee -a "$REPORT"

[ "$FAIL_COUNT" -gt 0 ] && exit 1 || exit 0
