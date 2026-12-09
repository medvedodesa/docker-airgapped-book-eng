#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BACKUP_BASE="${BACKUP_BASE:-/var/backups/harbor}"
HARBOR_DB_HOST="${HARBOR_DB_HOST:-localhost}"
HARBOR_DB_PORT="${HARBOR_DB_PORT:-5432}"
HARBOR_DB_USER="${HARBOR_DB_USER:-postgres}"
HARBOR_DATA_DIR="${HARBOR_DATA_DIR:-/data/registry}"
BACKUP_DATE=$(date +%Y%m%d%H%M%S)
BACKUP_DIR="$BACKUP_BASE/$BACKUP_DATE"
LOG="$BACKUP_DIR/backup.log"

log()  { echo -e "${GREEN}[$(date +%T)]${NC} $1" | tee -a "$LOG"; }
warn() { echo -e "${YELLOW}[$(date +%T)]${NC} $1" | tee -a "$LOG"; }
fail() { echo -e "${RED}[$(date +%T)]${NC} $1" | tee -a "$LOG"; }

mkdir -p "$BACKUP_DIR"

log "=== Harbor Full Backup ==="
log "Backup directory: $BACKUP_DIR"
log "Harbor: $(hostname)"

ERRORS=0

# PostgreSQL backup
log "--- PostgreSQL Backup ---"
DB_DUMP="$BACKUP_DIR/harbor-db-$BACKUP_DATE.sql.gz"
if command -v pg_dump &>/dev/null; then
  log "Dumping Harbor PostgreSQL database..."
  PGPASSWORD="${HARBOR_DB_PASSWORD:-}" \
    pg_dump -h "$HARBOR_DB_HOST" -p "$HARBOR_DB_PORT" -U "$HARBOR_DB_USER" \
    -d registry --no-password 2>/dev/null | gzip > "$DB_DUMP" || {
    # Try via Docker container (Harbor runs Postgres in Docker)
    warn "pg_dump not available locally — trying via Docker container..."
    HARBOR_DB_CONTAINER=$(docker ps --format '{{.Names}}' | grep -E "harbor-db|postgres" | head -1 || echo "")
    if [ -n "$HARBOR_DB_CONTAINER" ]; then
      docker exec "$HARBOR_DB_CONTAINER" \
        pg_dump -U postgres registry 2>/dev/null | gzip > "$DB_DUMP"
      log "Database backup via Docker container: OK"
    else
      fail "Cannot backup database — pg_dump unavailable and no Harbor DB container found"
      ((ERRORS++))
    fi
  }

  if [ -f "$DB_DUMP" ] && [ -s "$DB_DUMP" ]; then
    DB_SIZE=$(du -sh "$DB_DUMP" | awk '{print $1}')
    log "Database backup: $DB_DUMP ($DB_SIZE)"
  else
    fail "Database backup file is empty or missing"
    ((ERRORS++))
  fi
else
  warn "pg_dump not in PATH — attempting Docker-based backup"
fi

# Blob storage backup
log "--- Blob Storage Backup ---"
BLOB_ARCHIVE="$BACKUP_DIR/harbor-blobs-$BACKUP_DATE.tar.gz"
if [ -d "$HARBOR_DATA_DIR" ]; then
  log "Archiving blob storage: $HARBOR_DATA_DIR"
  tar -czf "$BLOB_ARCHIVE" -C "$(dirname "$HARBOR_DATA_DIR")" "$(basename "$HARBOR_DATA_DIR")" \
    --exclude="*/tmp/*" 2>/dev/null | tee -a "$LOG" || {
    fail "Blob storage backup failed"
    ((ERRORS++))
  }
  BLOB_SIZE=$(du -sh "$BLOB_ARCHIVE" | awk '{print $1}')
  log "Blob backup: $BLOB_ARCHIVE ($BLOB_SIZE)"
else
  warn "Harbor data dir not found: $HARBOR_DATA_DIR — skipping blob backup"
fi

# Harbor config backup
log "--- Configuration Backup ---"
CONF_ARCHIVE="$BACKUP_DIR/harbor-config-$BACKUP_DATE.tar.gz"
CONFIG_DIRS=("/opt/harbor" "/data/harbor" "/etc/harbor")
for dir in "${CONFIG_DIRS[@]}"; do
  if [ -d "$dir" ]; then
    tar -czf "$CONF_ARCHIVE" "$dir" 2>/dev/null && \
      log "Config backup: $CONF_ARCHIVE" && break
  fi
done

# Generate checksums
log "--- Checksums ---"
pushd "$BACKUP_DIR" > /dev/null
find . -type f ! -name "SHA256SUMS" ! -name "backup.log" -print0 | \
  sort -z | xargs -0 sha256sum > SHA256SUMS
log "SHA256SUMS: $(wc -l < SHA256SUMS) files"
popd > /dev/null

# Audit log entry
{
  echo "HARBOR_BACKUP"
  echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Host: $(hostname)"
  echo "Backup dir: $BACKUP_DIR"
  echo "Errors: $ERRORS"
  echo "Files: $(find "$BACKUP_DIR" -type f | wc -l)"
} >> "${BACKUP_BASE}/backup-audit.log"

log ""
log "=== Backup Summary ==="
log "Location: $BACKUP_DIR"
log "Errors: $ERRORS"
[ "$ERRORS" -gt 0 ] && { fail "Backup completed with errors"; exit 1; }
log "${GREEN}[PASS]${NC} Backup completed successfully"
