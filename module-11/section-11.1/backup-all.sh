#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BACKUP_BASE="${BACKUP_BASE:-/var/backups/airgap}"
BACKUP_DATE=$(date +%Y%m%d%H%M%S)
BACKUP_DIR="$BACKUP_BASE/$BACKUP_DATE"
LOG_FILE="$BACKUP_DIR/backup.log"
KEEP_DAYS="${KEEP_DAYS:-30}"
PROMETHEUS_GATEWAY="${PROMETHEUS_GATEWAY:-}"  # optional pushgateway for metrics

# Component flags
BACKUP_POSTGRES="${BACKUP_POSTGRES:-true}"
BACKUP_HARBOR="${BACKUP_HARBOR:-true}"
BACKUP_VAULT="${BACKUP_VAULT:-true}"
BACKUP_GITLAB="${BACKUP_GITLAB:-true}"
BACKUP_CONFIGS="${BACKUP_CONFIGS:-true}"

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
HARBOR_DATA="${HARBOR_DATA:-/data/registry}"
HARBOR_DB_CONTAINER="${HARBOR_DB_CONTAINER:-harbor-db}"
PG_HOST="${PG_HOST:-localhost}"
PG_USER="${PG_USER:-postgres}"

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

START_TIME=$(date +%s)
ERRORS=0

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }
warn() { echo -e "${YELLOW}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1" | tee -a "$LOG_FILE"; ((ERRORS++)); }

log "=== Unified Backup — Air-Gap Enclave ==="
log "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Backup dir: $BACKUP_DIR"

# Component 1: PostgreSQL
if [ "$BACKUP_POSTGRES" = "true" ]; then
  log ""
  log "--- PostgreSQL Backup ---"
  PG_DUMP="$BACKUP_DIR/postgres-all-$BACKUP_DATE.sql.gz"

  if command -v pg_dumpall &>/dev/null; then
    PGPASSWORD="${PG_PASSWORD:-}" pg_dumpall -h "$PG_HOST" -U "$PG_USER" \
      --no-password 2>/dev/null | gzip > "$PG_DUMP" && \
      log "PostgreSQL: $(du -sh "$PG_DUMP" | awk '{print $1}')" || fail "PostgreSQL backup failed"
  elif [ -n "$HARBOR_DB_CONTAINER" ] && docker ps --format '{{.Names}}' | grep -q "$HARBOR_DB_CONTAINER"; then
    docker exec "$HARBOR_DB_CONTAINER" \
      pg_dumpall -U postgres 2>/dev/null | gzip > "$PG_DUMP" && \
      log "PostgreSQL (via Docker): $(du -sh "$PG_DUMP" | awk '{print $1}')" || \
      fail "PostgreSQL Docker backup failed"
  else
    warn "PostgreSQL: no pg_dumpall and Harbor DB container not found"
  fi
fi

# Component 2: Harbor blob storage
if [ "$BACKUP_HARBOR" = "true" ]; then
  log ""
  log "--- Harbor Backup ---"
  HARBOR_BLOB_ARCHIVE="$BACKUP_DIR/harbor-blobs-$BACKUP_DATE.tar.gz"

  if [ -d "$HARBOR_DATA" ]; then
    tar -czf "$HARBOR_BLOB_ARCHIVE" -C "$(dirname "$HARBOR_DATA")" \
      "$(basename "$HARBOR_DATA")" --exclude="*/tmp/*" 2>/dev/null && \
      log "Harbor blobs: $(du -sh "$HARBOR_BLOB_ARCHIVE" | awk '{print $1}')" || \
      fail "Harbor blob backup failed"
  else
    warn "Harbor data dir not found: $HARBOR_DATA"
  fi
fi

# Component 3: Vault Raft snapshot
if [ "$BACKUP_VAULT" = "true" ] && [ -n "$VAULT_TOKEN" ]; then
  log ""
  log "--- Vault Backup ---"
  VAULT_SNAPSHOT="$BACKUP_DIR/vault-raft-$BACKUP_DATE.snap"
  export VAULT_ADDR VAULT_TOKEN
  vault operator raft snapshot save "$VAULT_SNAPSHOT" 2>/dev/null && \
    log "Vault snapshot: $(du -sh "$VAULT_SNAPSHOT" | awk '{print $1}')" || \
    fail "Vault snapshot failed"
elif [ "$BACKUP_VAULT" = "true" ]; then
  warn "Vault: VAULT_TOKEN not set — skipping Vault backup"
fi

# Component 4: GitLab
if [ "$BACKUP_GITLAB" = "true" ] && command -v gitlab-rake &>/dev/null; then
  log ""
  log "--- GitLab Backup ---"
  GITLAB_TIMESTAMP=$(gitlab-rake gitlab:backup:create BACKUP="$BACKUP_DATE" \
    STRATEGY=copy SKIP=builds,artifacts 2>/dev/null | \
    grep "Backup task is done" | awk '{print $NF}' || echo "")

  GITLAB_ARCHIVE=$(find /var/opt/gitlab/backups -name "${BACKUP_DATE}*gitlab_backup.tar" 2>/dev/null | head -1 || echo "")
  if [ -n "$GITLAB_ARCHIVE" ]; then
    mv "$GITLAB_ARCHIVE" "$BACKUP_DIR/"
    log "GitLab: $(du -sh "$BACKUP_DIR/$(basename "$GITLAB_ARCHIVE")" | awk '{print $1}')"

    # Backup gitlab-secrets.json (not included in standard backup)
    [ -f /etc/gitlab/gitlab-secrets.json ] && \
      cp /etc/gitlab/gitlab-secrets.json "$BACKUP_DIR/gitlab-secrets-$BACKUP_DATE.json" && \
      log "GitLab secrets.json: backed up"
  else
    fail "GitLab backup archive not found"
  fi
fi

# Component 5: Configuration files
if [ "$BACKUP_CONFIGS" = "true" ]; then
  log ""
  log "--- Configuration Backup ---"
  CONFIG_DIRS=("/etc/docker" "/etc/harbor" "/opt/monitoring-config" "/etc/vault.d" "/etc/gitlab")
  CONFIG_ARCHIVE="$BACKUP_DIR/configs-$BACKUP_DATE.tar.gz"
  EXISTING_DIRS=()
  for d in "${CONFIG_DIRS[@]}"; do [ -d "$d" ] && EXISTING_DIRS+=("$d"); done
  if [ "${#EXISTING_DIRS[@]}" -gt 0 ]; then
    tar -czf "$CONFIG_ARCHIVE" "${EXISTING_DIRS[@]}" 2>/dev/null && \
      log "Configs: $(du -sh "$CONFIG_ARCHIVE" | awk '{print $1}')" || \
      warn "Config backup partial — some dirs may be inaccessible"
  fi
fi

# Compute checksums
log ""
log "--- Computing Checksums ---"
pushd "$BACKUP_DIR" > /dev/null
find . -type f ! -name "SHA256SUMS" ! -name "backup.log" -print0 | \
  sort -z | xargs -0 sha256sum > SHA256SUMS
CHECKSUM_COUNT=$(wc -l < SHA256SUMS)
log "SHA256SUMS: $CHECKSUM_COUNT files"
popd > /dev/null

# Rotate old backups
find "$BACKUP_BASE" -maxdepth 1 -type d -mtime "+$KEEP_DAYS" -exec rm -rf {} + 2>/dev/null || true
RETAINED=$(find "$BACKUP_BASE" -maxdepth 1 -type d | wc -l)
log "Retained backup sets: $RETAINED"

# Update Prometheus metric
END_TIME=$(date +%s)
DURATION=$(( END_TIME - START_TIME ))
if [ -n "$PROMETHEUS_GATEWAY" ]; then
  echo "backup_last_success_timestamp_seconds $(date +%s)" | \
    curl -s --data-binary @- "$PROMETHEUS_GATEWAY/metrics/job/airgap_backup" 2>/dev/null || true
  echo "backup_duration_seconds $DURATION" | \
    curl -s --data-binary @- "$PROMETHEUS_GATEWAY/metrics/job/airgap_backup" 2>/dev/null || true
fi

log ""
log "=== Backup Summary ==="
log "Duration: ${DURATION}s | Errors: $ERRORS"
log "Location: $BACKUP_DIR"
TOTAL_SIZE=$(du -sh "$BACKUP_DIR" | awk '{print $1}')
log "Total size: $TOTAL_SIZE"

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) BACKUP_COMPLETE dir=$BACKUP_DIR errors=$ERRORS duration=${DURATION}s size=$TOTAL_SIZE" \
  >> "$BACKUP_BASE/backup-audit.log"

[ "$ERRORS" -gt 0 ] && exit 1 || exit 0
