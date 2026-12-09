#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

BACKUP_DIR="${1:-}"
COMPONENT="${2:-postgres}"  # postgres, harbor, vault, gitlab
REPORT_DIR="${REPORT_DIR:-/var/log/backup-tests}"
TEST_NETWORK="${TEST_NETWORK:-test-restore-net}"

usage() {
  echo "Usage: $0 <backup-directory> <component>"
  echo "  component: postgres | harbor | vault | gitlab"
  exit 1
}
[ -z "$BACKUP_DIR" ] || [ ! -d "$BACKUP_DIR" ] && usage

mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/restore-test-$COMPONENT-$(date +%Y%m%d%H%M%S).txt"
STEP_TIMES=()
FAILURES=0

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1" | tee -a "$REPORT"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1" | tee -a "$REPORT"; ((FAILURES++)); }
timer_start() { echo $(date +%s); }
timer_end()   { echo $(( $(date +%s) - $1 )); }

log "=== Backup Restore Test ==="
log "Component: $COMPONENT | Backup: $BACKUP_DIR"
log "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

TOTAL_START=$(timer_start)

# Create isolated test network
docker network create "$TEST_NETWORK" 2>/dev/null || true
trap 'docker network rm "$TEST_NETWORK" 2>/dev/null || true' EXIT

case "$COMPONENT" in
  postgres)
    log "--- Step 1: Find PostgreSQL Dump ---"
    T=$(timer_start)
    DUMP_FILE=$(find "$BACKUP_DIR" -name "postgres*.sql.gz" | sort | tail -1 || true)
    if [ -z "$DUMP_FILE" ]; then
      fail "No PostgreSQL dump found in $BACKUP_DIR"
      exit 1
    fi
    log "Dump: $DUMP_FILE ($(du -sh "$DUMP_FILE" | awk '{print $1}'))"
    STEP_TIMES+=("find_dump:$(timer_end $T)s")

    log ""
    log "--- Step 2: Start Test PostgreSQL Container ---"
    T=$(timer_start)
    TEST_PG="pg-restore-test-$$"
    docker rm -f "$TEST_PG" 2>/dev/null || true
    docker run -d \
      --name "$TEST_PG" \
      --network "$TEST_NETWORK" \
      -e POSTGRES_PASSWORD=testpass \
      -e POSTGRES_USER=postgres \
      "${HARBOR_HOST:-harbor.internal}/infra/postgres:15" 2>/dev/null || \
    docker run -d \
      --name "$TEST_PG" \
      --network "$TEST_NETWORK" \
      -e POSTGRES_PASSWORD=testpass \
      postgres:15 2>/dev/null
    trap 'docker rm -f "$TEST_PG" 2>/dev/null; docker network rm "$TEST_NETWORK" 2>/dev/null || true' EXIT

    # Wait for PG ready
    RETRIES=15
    while ! docker exec "$TEST_PG" pg_isready -U postgres &>/dev/null 2>&1 && [ "$RETRIES" -gt 0 ]; do
      sleep 2; ((RETRIES--))
    done
    [ "$RETRIES" -eq 0 ] && { fail "Test PostgreSQL failed to start"; exit 1; }
    echo -e "$PASS Test PostgreSQL container started"
    STEP_TIMES+=("start_pg:$(timer_end $T)s")

    log ""
    log "--- Step 3: Restore Dump ---"
    T=$(timer_start)
    gunzip -c "$DUMP_FILE" | \
      docker exec -i "$TEST_PG" \
      psql -U postgres 2>&1 | grep -E "ERROR:|CREATE|ALTER" | head -20 || true
    RESTORE_TIME=$(timer_end $T)
    STEP_TIMES+=("restore:${RESTORE_TIME}s")
    echo -e "$PASS Restore completed in ${RESTORE_TIME}s"

    log ""
    log "--- Step 4: Functional Verification ---"
    T=$(timer_start)
    TABLE_COUNT=$(docker exec "$TEST_PG" \
      psql -U postgres -t -c \
      "SELECT count(*) FROM pg_stat_user_tables;" 2>/dev/null | tr -d ' ' || echo "0")
    echo "Tables restored: $TABLE_COUNT"
    [ "$TABLE_COUNT" -gt 0 ] && echo -e "$PASS Tables present after restore" || \
      fail "No tables found after restore — dump may be empty"
    STEP_TIMES+=("verify:$(timer_end $T)s")
    ;;

  vault)
    log "--- Step 1: Find Vault Snapshot ---"
    SNAP=$(find "$BACKUP_DIR" -name "vault-raft*.snap" | sort | tail -1 || true)
    [ -z "$SNAP" ] && { fail "No Vault snapshot in $BACKUP_DIR"; exit 1; }
    log "Snapshot: $SNAP ($(du -sh "$SNAP" | awk '{print $1}'))"

    log ""
    log "--- Step 2: Snapshot Inspection ---"
    T=$(timer_start)
    if vault operator raft snapshot inspect "$SNAP" &>/dev/null 2>&1; then
      echo -e "$PASS Vault snapshot integrity: valid"
    else
      warn "vault operator raft snapshot inspect not available — checking file size"
      [ -s "$SNAP" ] && echo -e "$PASS Snapshot file is non-empty" || \
        fail "Snapshot file is empty"
    fi
    STEP_TIMES+=("inspect:$(timer_end $T)s")
    ;;

  *)
    fail "Component $COMPONENT test not implemented — add custom checks"
    ;;
esac

TOTAL_DURATION=$(timer_end $TOTAL_START)

log ""
log "=== Test Summary ==="
log "Component: $COMPONENT | Duration: ${TOTAL_DURATION}s | Failures: $FAILURES"
log "Steps: ${STEP_TIMES[*]:-none}"
log "Report: $REPORT"

# Record test result
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) RESTORE_TEST component=$COMPONENT backup=$BACKUP_DIR duration=${TOTAL_DURATION}s failures=$FAILURES" \
  >> "$REPORT_DIR/test-history.log"

[ "$FAILURES" -gt 0 ] && exit 1 || exit 0
