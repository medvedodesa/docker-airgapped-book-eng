#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

TRIVY_DB_DIR="${TRIVY_DB_DIR:-/var/lib/trivy}"
PROMETHEUS_GATEWAY="${PROMETHEUS_GATEWAY:-}"
WARN_DAYS="${WARN_DAYS:-30}"
FAIL_DAYS="${FAIL_DAYS:-60}"
METRIC_NAME="trivy_db_age_days"
FINDINGS=0

echo "=== Trivy Database Freshness Check ==="
echo "DB dir: $TRIVY_DB_DIR | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo "Warn at: ${WARN_DAYS}d | Fail at: ${FAIL_DAYS}d"
echo ""

NOW_EPOCH=$(date +%s)
DB_AGE_DAYS=-1

# Method 1: Check trivy metadata.json
METADATA_FILE=$(find "$TRIVY_DB_DIR" -name "metadata.json" 2>/dev/null | head -1 || echo "")
if [ -n "$METADATA_FILE" ] && [ -f "$METADATA_FILE" ]; then
  DB_UPDATED=$(python3 -c "
import json, sys
try:
    d = json.load(open('$METADATA_FILE'))
    print(d.get('UpdatedAt', d.get('DownloadedAt', '')))
except: print('')
" 2>/dev/null || echo "")

  if [ -n "$DB_UPDATED" ]; then
    DB_EPOCH=$(date -d "${DB_UPDATED%%.*}" +%s 2>/dev/null || \
               date -j -f "%Y-%m-%dT%H:%M:%S" "${DB_UPDATED%%.*}" +%s 2>/dev/null || echo "0")
    if [ "$DB_EPOCH" -gt 0 ]; then
      DB_AGE_DAYS=$(( (NOW_EPOCH - DB_EPOCH) / 86400 ))
      echo "DB updated: $DB_UPDATED"
      echo "DB age:     ${DB_AGE_DAYS} days"
    fi
  fi
fi

# Method 2: Fall back to filesystem mtime of DB files
if [ "$DB_AGE_DAYS" -lt 0 ]; then
  DB_FILE=$(find "$TRIVY_DB_DIR" -name "*.db" -o -name "trivy.db" 2>/dev/null | head -1 || echo "")
  if [ -n "$DB_FILE" ]; then
    DB_MTIME=$(stat -c %Y "$DB_FILE" 2>/dev/null || \
               stat -f %m "$DB_FILE" 2>/dev/null || echo "0")
    DB_AGE_DAYS=$(( (NOW_EPOCH - DB_MTIME) / 86400 ))
    DB_UPDATED=$(date -d "@$DB_MTIME" -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || \
                 date -r "$DB_MTIME" -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo "unknown")
    echo "DB file mtime: $DB_UPDATED"
    echo "DB age:        ${DB_AGE_DAYS} days"
  fi
fi

# Method 3: Query trivy version output
if [ "$DB_AGE_DAYS" -lt 0 ] && command -v trivy &>/dev/null; then
  TRIVY_VER=$(trivy --cache-dir "$TRIVY_DB_DIR" version 2>/dev/null || echo "")
  DB_DATE=$(echo "$TRIVY_VER" | grep -i "db\|database\|updated" | grep -oE "[0-9]{4}-[0-9]{2}-[0-9]{2}" | head -1 || echo "")
  if [ -n "$DB_DATE" ]; then
    DB_EPOCH=$(date -d "$DB_DATE" +%s 2>/dev/null || echo "0")
    DB_AGE_DAYS=$(( (NOW_EPOCH - DB_EPOCH) / 86400 ))
    echo "DB date (from trivy version): $DB_DATE"
    echo "DB age: ${DB_AGE_DAYS} days"
  fi
fi

# Evaluate age
echo ""
if [ "$DB_AGE_DAYS" -lt 0 ]; then
  echo -e "$WARN Cannot determine Trivy DB age — DB may not be installed"
  echo "      Install with: update-trivy-db.sh"
  DB_AGE_DAYS=999
  ((FINDINGS++))
elif [ "$DB_AGE_DAYS" -ge "$FAIL_DAYS" ]; then
  echo -e "$FAIL Trivy DB age: ${DB_AGE_DAYS} days ≥ ${FAIL_DAYS}d — CRITICAL"
  echo "     New vulnerabilities since last update are invisible to scans."
  echo "     Run update-trivy-db.sh immediately."
  ((FINDINGS++))
elif [ "$DB_AGE_DAYS" -ge "$WARN_DAYS" ]; then
  echo -e "$WARN Trivy DB age: ${DB_AGE_DAYS} days ≥ ${WARN_DAYS}d — schedule update"
  echo "     Run update-trivy-db.sh within $(( FAIL_DAYS - DB_AGE_DAYS )) days."
  ((FINDINGS++))
else
  echo -e "$PASS Trivy DB age: ${DB_AGE_DAYS} days (within ${WARN_DAYS}d threshold)"
fi

# Export Prometheus metric
if [ -n "$PROMETHEUS_GATEWAY" ]; then
  cat << EOF | curl -s --data-binary @- "$PROMETHEUS_GATEWAY/metrics/job/trivy_db_check" 2>/dev/null || true
# HELP $METRIC_NAME Age of Trivy vulnerability database in days
# TYPE $METRIC_NAME gauge
${METRIC_NAME}{host="$(hostname)"} $DB_AGE_DAYS
trivy_db_check_timestamp_seconds{host="$(hostname)"} $(date +%s)
EOF
  echo "Metric pushed: $METRIC_NAME=$DB_AGE_DAYS → $PROMETHEUS_GATEWAY"
fi

# Also write to a node_exporter textfile dir if available
TEXTFILE_DIR="${PROMETHEUS_TEXTFILE_DIR:-/var/lib/prometheus/node-exporter}"
if [ -d "$TEXTFILE_DIR" ]; then
  cat > "$TEXTFILE_DIR/trivy_db_age.prom" << EOF
# HELP $METRIC_NAME Age of Trivy vulnerability database in days
# TYPE $METRIC_NAME gauge
${METRIC_NAME}{host="$(hostname)"} $DB_AGE_DAYS
EOF
  echo "Textfile metric written: $TEXTFILE_DIR/trivy_db_age.prom"
fi

echo ""
echo "=== Summary ==="
echo "DB age: ${DB_AGE_DAYS} days | Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
