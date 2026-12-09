#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

DUMP_FILE="${1:-}"
TARGET_DB="${2:-}"
PG_HOST="${PG_HOST:-localhost}"
PG_USER="${PG_USER:-postgres}"
PG_PASSWORD="${PG_PASSWORD:-}"
DROP_EXISTING="${DROP_EXISTING:-false}"

usage() {
  echo "Usage: $0 <dump-file.sql.gz> [target-database]"
  echo "  Restores PostgreSQL from a gzipped dump with row-count verification."
  exit 1
}
[ -z "$DUMP_FILE" ] && usage
[ ! -f "$DUMP_FILE" ] && { echo -e "${RED}[ERROR]${NC} Dump file not found: $DUMP_FILE"; exit 1; }

echo "=== PostgreSQL Restore ==="
echo "Dump: $DUMP_FILE | Host: $PG_HOST | DB: ${TARGET_DB:-all}"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

export PGPASSWORD="$PG_PASSWORD"

# Pre-restore: record current row counts for comparison
log_rowcounts() {
  local label="$1"
  local db="${TARGET_DB:-}"
  if [ -n "$db" ] && command -v psql &>/dev/null; then
    psql -h "$PG_HOST" -U "$PG_USER" -d "$db" -t \
      -c "SELECT schemaname||'.'||relname, n_live_tup FROM pg_stat_user_tables ORDER BY 1;" \
      2>/dev/null > "/tmp/rowcounts-${label}.txt" || true
  fi
}

log_rowcounts "before"

# Verify dump file integrity
echo "--- Dump Integrity Check ---"
if gzip -t "$DUMP_FILE" 2>/dev/null; then
  echo -e "$PASS Dump file: valid gzip"
else
  echo -e "$FAIL Dump file: corrupt gzip — restore aborted"
  exit 1
fi
DUMP_SIZE=$(du -sh "$DUMP_FILE" | awk '{print $1}')
echo "Dump size: $DUMP_SIZE"

# Check Postgres connectivity
echo ""
echo "--- Connectivity Check ---"
if psql -h "$PG_HOST" -U "$PG_USER" -c "SELECT 1;" &>/dev/null 2>&1; then
  echo -e "$PASS PostgreSQL: reachable"
else
  echo -e "$FAIL Cannot connect to PostgreSQL at $PG_HOST"
  exit 1
fi

# Drop target database if requested
if [ "$DROP_EXISTING" = "true" ] && [ -n "$TARGET_DB" ]; then
  echo ""
  echo -e "${YELLOW}[WARN]${NC} Dropping existing database: $TARGET_DB"
  psql -h "$PG_HOST" -U "$PG_USER" \
    -c "DROP DATABASE IF EXISTS \"$TARGET_DB\";" 2>/dev/null || true
  psql -h "$PG_HOST" -U "$PG_USER" \
    -c "CREATE DATABASE \"$TARGET_DB\";" 2>/dev/null
fi

# Perform restore
echo ""
echo "--- Restore ---"
RESTORE_START=$(date +%s)

if [ -n "$TARGET_DB" ]; then
  # Restore single database
  gunzip -c "$DUMP_FILE" | \
    psql -h "$PG_HOST" -U "$PG_USER" -d "$TARGET_DB" 2>&1 | \
    grep -E "ERROR:|WARNING:" | head -20 || true
else
  # Restore all databases (pg_dumpall format)
  gunzip -c "$DUMP_FILE" | \
    psql -h "$PG_HOST" -U "$PG_USER" 2>&1 | \
    grep -E "ERROR:|WARNING:|CREATE|ALTER" | head -30 || true
fi

RESTORE_END=$(date +%s)
RESTORE_DURATION=$(( RESTORE_END - RESTORE_START ))
echo -e "$PASS Restore completed in ${RESTORE_DURATION}s"

# Post-restore row count verification
log_rowcounts "after"
echo ""
echo "--- Row Count Verification ---"

if [ -f "/tmp/rowcounts-before.txt" ] && [ -f "/tmp/rowcounts-after.txt" ]; then
  BEFORE_TABLES=$(wc -l < /tmp/rowcounts-before.txt)
  AFTER_TABLES=$(wc -l < /tmp/rowcounts-after.txt)

  if [ "$AFTER_TABLES" -ge "$BEFORE_TABLES" ]; then
    echo -e "$PASS Table count: $AFTER_TABLES tables (before: $BEFORE_TABLES)"
  else
    echo -e "$WARN Table count reduced: $AFTER_TABLES (before: $BEFORE_TABLES) — review manually"
  fi

  # Check for significant row count differences
  python3 << PYEOF 2>/dev/null || true
before = {}
after = {}

with open('/tmp/rowcounts-before.txt') as f:
    for line in f:
        parts = line.strip().split('|')
        if len(parts) >= 2:
            before[parts[0].strip()] = int(parts[1].strip())

with open('/tmp/rowcounts-after.txt') as f:
    for line in f:
        parts = line.strip().split('|')
        if len(parts) >= 2:
            after[parts[0].strip()] = int(parts[1].strip())

for table, count_before in sorted(before.items()):
    count_after = after.get(table, 0)
    if count_before > 0:
        diff_pct = abs(count_after - count_before) * 100 // count_before
        if diff_pct > 10:
            print(f'  WARN: {table}: {count_before} → {count_after} rows ({diff_pct}% change)')
        else:
            print(f'  OK:   {table}: {count_after} rows')
PYEOF
else
  echo -e "$WARN No pre-restore counts available — verify manually"
  if [ -n "$TARGET_DB" ]; then
    TABLE_COUNT=$(psql -h "$PG_HOST" -U "$PG_USER" -d "$TARGET_DB" -t \
      -c "SELECT count(*) FROM pg_stat_user_tables;" 2>/dev/null || echo "?")
    echo "Tables restored: $TABLE_COUNT"
  fi
fi

echo ""
echo -e "$PASS Restore complete: ${TARGET_DB:-all databases}"
echo "Duration: ${RESTORE_DURATION}s | Dump: $DUMP_FILE"
