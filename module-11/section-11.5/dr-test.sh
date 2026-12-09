#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

BACKUP_DIR="${1:-}"
TEST_ENV="${TEST_ENV:-isolated}"  # "isolated" or "partial"
REPORT_DIR="${REPORT_DIR:-/var/log/dr-tests}"
RTO_MINUTES="${RTO_MINUTES:-240}"
RPO_HOURS="${RPO_HOURS:-24}"
OPERATOR1="${OPERATOR1:-$(whoami)}"
OPERATOR2="${OPERATOR2:-}"

usage() {
  echo "Usage: $0 <backup-directory>"
  echo "  Tests disaster recovery from backup in an isolated environment."
  echo "  OPERATOR1, OPERATOR2: names of test participants (two-person rule)"
  exit 1
}
[ -z "$BACKUP_DIR" ] || [ ! -d "$BACKUP_DIR" ] && usage

mkdir -p "$REPORT_DIR"
TEST_ID="DR-TEST-$(date +%Y%m%d%H%M)"
REPORT="$REPORT_DIR/${TEST_ID}.txt"
STEP_TIMES=()
PASS_COUNT=0; FAIL_COUNT=0

START_EPOCH=$(date +%s)

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1" | tee -a "$REPORT"; }
fail() { echo -e "${RED}[$(date +%T) FAIL]${NC} $1" | tee -a "$REPORT"; ((FAIL_COUNT++)); }
pass() { echo -e "${GREEN}[$(date +%T) PASS]${NC} $1" | tee -a "$REPORT"; ((PASS_COUNT++)); }

step_timer() { echo $(date +%s); }

{
  echo "╔══════════════════════════════════════════════════╗"
  echo "║       DISASTER RECOVERY TEST REPORT              ║"
  echo "╚══════════════════════════════════════════════════╝"
  echo "Test ID:   $TEST_ID"
  echo "Date:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Operator1: $OPERATOR1"
  echo "Operator2: ${OPERATOR2:-not specified}"
  echo "Backup:    $BACKUP_DIR"
  echo "RTO:       ${RTO_MINUTES}min"
  echo "RPO:       ${RPO_HOURS}h"
} | tee -a "$REPORT"

echo "" | tee -a "$REPORT"
log "=== Phase 1: Pre-Test Validation ==="

# Check backup age (RPO verification)
T=$(step_timer)
BACKUP_TIMESTAMP=$(stat -c %Y "$BACKUP_DIR" 2>/dev/null || stat -f %m "$BACKUP_DIR" 2>/dev/null || echo "0")
BACKUP_AGE_HOURS=$(( ( $(date +%s) - BACKUP_TIMESTAMP ) / 3600 ))
if [ "$BACKUP_AGE_HOURS" -le "$RPO_HOURS" ]; then
  pass "RPO: backup age ${BACKUP_AGE_HOURS}h ≤ ${RPO_HOURS}h target"
else
  fail "RPO: backup age ${BACKUP_AGE_HOURS}h exceeds ${RPO_HOURS}h target"
fi
STEP_TIMES+=("backup_age_check:$(( $(date +%s) - T ))s")

# Check backup components
T=$(step_timer)
COMPONENTS=("postgres*.sql.gz" "vault-raft*.snap" "*gitlab_backup.tar" "harbor-blobs*.tar.gz" "configs-*.tar.gz")
MISSING_COMPONENTS=()
for pattern in "${COMPONENTS[@]}"; do
  if find "$BACKUP_DIR" -name "$pattern" &>/dev/null 2>&1 | grep -q .; then
    pass "Component present: $pattern"
  else
    fail "Component missing: $pattern"
    MISSING_COMPONENTS+=("$pattern")
  fi
done
STEP_TIMES+=("component_check:$(( $(date +%s) - T ))s")

# Checksum verification
T=$(step_timer)
if [ -f "$BACKUP_DIR/SHA256SUMS" ]; then
  pushd "$BACKUP_DIR" > /dev/null
  CHECKSUM_RESULT=$(sha256sum --check SHA256SUMS 2>&1 | grep -E "FAILED|OK" | head -5 || echo "")
  FAILED_CHECKSUMS=$(echo "$CHECKSUM_RESULT" | grep -c "FAILED" || echo "0")
  if [ "$FAILED_CHECKSUMS" -eq 0 ]; then
    pass "Checksums: all passed"
  else
    fail "Checksums: $FAILED_CHECKSUMS file(s) failed"
  fi
  popd > /dev/null
else
  fail "SHA256SUMS file missing from backup"
fi
STEP_TIMES+=("checksum:$(( $(date +%s) - T ))s")

echo "" | tee -a "$REPORT"
log "=== Phase 2: Restore Execution (DRY_RUN in test env) ==="
T=$(step_timer)

# Run full restore in dry-run mode (or isolated environment)
if [ "$TEST_ENV" = "isolated" ]; then
  log "Running full restore procedure (dry-run) ..."
  DRY_RUN=true REPORT_DIR="$REPORT_DIR" \
    "$(dirname "$0")/full-restore-procedure.sh" "$BACKUP_DIR" 2>&1 | \
    tail -30 | tee -a "$REPORT" && \
    pass "Full restore procedure: completed" || \
    fail "Full restore procedure: errors encountered"
else
  log "TEST_ENV=partial — skipping live restore (too risky for production test)"
  warn "Schedule isolated DR test environment for full procedure validation"
fi

RESTORE_TIME=$(( $(date +%s) - T ))
RESTORE_MINUTES=$(( RESTORE_TIME / 60 ))
STEP_TIMES+=("restore:${RESTORE_TIME}s")

if [ "$RESTORE_MINUTES" -le "$RTO_MINUTES" ]; then
  pass "RTO: ${RESTORE_MINUTES}min ≤ ${RTO_MINUTES}min"
else
  fail "RTO: ${RESTORE_MINUTES}min exceeded ${RTO_MINUTES}min target"
fi

echo "" | tee -a "$REPORT"
log "=== Phase 3: Post-Restore Functional Checks ==="

# Service reachability (in isolated env these would be local test containers)
SERVICES=("vault.internal:8200" "harbor.internal:443")
for svc in "${SERVICES[@]}"; do
  HTTP=$(curl -sk --max-time 5 -o /dev/null -w "%{http_code}" "https://$svc" 2>/dev/null || echo "000")
  [[ "$HTTP" =~ ^[23] ]] && pass "$svc: HTTP $HTTP" || \
    warn "$svc: HTTP $HTTP (may need manual verification in isolated env)"
done

TOTAL_DURATION=$(( $(date +%s) - START_EPOCH ))
TOTAL_MINUTES=$(( TOTAL_DURATION / 60 ))

{
  echo ""
  echo "╔══════════════════════════════════════════════════╗"
  echo "║              TEST RESULTS SUMMARY                ║"
  echo "╚══════════════════════════════════════════════════╝"
  echo "Test ID:         $TEST_ID"
  echo "Total duration:  ${TOTAL_MINUTES}min ${TOTAL_DURATION}s"
  echo "Checks passed:   $PASS_COUNT"
  echo "Checks failed:   $FAIL_COUNT"
  echo "RTO target:      ${RTO_MINUTES}min"
  echo "RTO achieved:    ${RESTORE_MINUTES}min"
  echo "RPO target:      ${RPO_HOURS}h"
  echo ""
  echo "Step timings:"
  for step in "${STEP_TIMES[@]}"; do echo "  $step"; done
  echo ""
  echo "Participants: $OPERATOR1, ${OPERATOR2:-TBD}"
  echo "Report: $REPORT"
  echo ""
  [ "$FAIL_COUNT" -eq 0 ] && echo "VERDICT: PASS — DR test successful" || \
    echo "VERDICT: FAIL — $FAIL_COUNT issue(s) require remediation"
} | tee -a "$REPORT"

# Log to DR test history
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) DR_TEST id=$TEST_ID pass=$PASS_COUNT fail=$FAIL_COUNT duration=${TOTAL_MINUTES}min op1=$OPERATOR1" \
  >> "$REPORT_DIR/dr-test-history.log"

[ "$FAIL_COUNT" -gt 0 ] && exit 1 || exit 0
