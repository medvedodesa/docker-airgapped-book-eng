#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BACKUP_DIR="${BACKUP_DIR:-/var/backups/gitlab}"
KEEP_DAYS="${KEEP_DAYS:-30}"
BACKUP_DATE=$(date +%Y%m%d%H%M%S)

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
command -v gitlab-rake &>/dev/null || fail "GitLab not installed"

mkdir -p "$BACKUP_DIR"

log "=== GitLab Backup ==="
log "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Check GitLab health
if ! gitlab-ctl status 2>/dev/null | grep -q "run: puma"; then
  log "Warning: GitLab puma not running — backup may be incomplete"
fi

# Create application backup
log "Creating GitLab application backup..."
gitlab-rake gitlab:backup:create \
  BACKUP="$BACKUP_DATE" \
  STRATEGY=copy \
  GZIP_RSYNCABLE=yes 2>&1 | tee /tmp/gitlab-backup-$BACKUP_DATE.log | tail -20

BACKUP_FILE=$(find /var/opt/gitlab/backups -name "${BACKUP_DATE}*gitlab_backup.tar" 2>/dev/null | head -1 || echo "")

if [ -z "$BACKUP_FILE" ]; then
  fail "Backup file not found after gitlab-rake backup"
fi

log "Backup: $BACKUP_FILE ($(du -sh "$BACKUP_FILE" | awk '{print $1}'))"

# Move to backup directory
mv "$BACKUP_FILE" "$BACKUP_DIR/"
BACKUP_FILE="$BACKUP_DIR/$(basename "$BACKUP_FILE")"

# Backup configuration (secrets not included in app backup)
CONFIG_ARCHIVE="$BACKUP_DIR/gitlab-config-$BACKUP_DATE.tar.gz"
tar -czf "$CONFIG_ARCHIVE" \
  /etc/gitlab/gitlab.rb \
  /etc/gitlab/gitlab-secrets.json \
  /etc/gitlab/ssl/ 2>/dev/null
log "Config backup: $CONFIG_ARCHIVE"

# Generate checksums
pushd "$BACKUP_DIR" > /dev/null
sha256sum "$(basename "$BACKUP_FILE")" "$(basename "$CONFIG_ARCHIVE")" > \
  "gitlab-backup-${BACKUP_DATE}-SHA256SUMS"
popd > /dev/null

# Rotate old backups
find "$BACKUP_DIR" -name "*gitlab_backup.tar" -mtime "+$KEEP_DAYS" -delete 2>/dev/null || true
find "$BACKUP_DIR" -name "gitlab-config-*.tar.gz" -mtime "+$KEEP_DAYS" -delete 2>/dev/null || true

REMAINING=$(find "$BACKUP_DIR" -name "*gitlab_backup.tar" | wc -l)
log "Retained: $REMAINING backup(s)"

echo ""
echo -e "${GREEN}[PASS]${NC} GitLab backup complete"
echo "  App:    $BACKUP_FILE"
echo "  Config: $CONFIG_ARCHIVE"
echo ""
echo "Restore: gitlab-rake gitlab:backup:restore BACKUP=$BACKUP_DATE"
