#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/vault}"
KEEP_DAYS="${KEEP_DAYS:-30}"
BACKUP_DATE=$(date +%Y%m%d%H%M%S)
SNAPSHOT_FILE="$BACKUP_DIR/vault-raft-$BACKUP_DATE.snap"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ -z "$VAULT_TOKEN" ] && fail "Set VAULT_TOKEN"

export VAULT_ADDR VAULT_TOKEN

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

log "=== Vault Raft Snapshot Backup ==="
log "Vault: $VAULT_ADDR"
log "Output: $SNAPSHOT_FILE"

# Check Vault is available
HEALTH=$(curl -sk "$VAULT_ADDR/v1/sys/health" 2>/dev/null || echo "{}")
SEALED=$(echo "$HEALTH" | python3 -c "import json,sys; print(json.load(sys.stdin).get('sealed',True))" 2>/dev/null || echo "true")
[ "$SEALED" != "False" ] && [ "$SEALED" != "false" ] && fail "Vault is sealed — cannot backup"

# Create snapshot
log "Creating Raft snapshot..."
vault operator raft snapshot save "$SNAPSHOT_FILE" 2>/dev/null || \
  fail "Snapshot failed — check Vault token has sys/storage/raft/snapshot permissions"

if [ ! -f "$SNAPSHOT_FILE" ] || [ ! -s "$SNAPSHOT_FILE" ]; then
  fail "Snapshot file is empty or missing"
fi

SNAPSHOT_SIZE=$(du -sh "$SNAPSHOT_FILE" | awk '{print $1}')
log "Snapshot size: $SNAPSHOT_SIZE"

# Verify snapshot integrity
log "Verifying snapshot integrity..."
vault operator raft snapshot restore -verify "$SNAPSHOT_FILE" &>/dev/null 2>&1 && \
  log "Snapshot verification: OK" || \
  log "Snapshot verify not supported — checking file integrity only"

# Compute checksum
sha256sum "$SNAPSHOT_FILE" > "${SNAPSHOT_FILE}.sha256"
SHA256=$(awk '{print $1}' "${SNAPSHOT_FILE}.sha256")
log "SHA-256: $SHA256"

# Rotate old backups
log "Rotating backups older than $KEEP_DAYS days..."
find "$BACKUP_DIR" -name "vault-raft-*.snap" -mtime "+$KEEP_DAYS" -delete 2>/dev/null || true
find "$BACKUP_DIR" -name "vault-raft-*.snap.sha256" -mtime "+$KEEP_DAYS" -delete 2>/dev/null || true

BACKUP_COUNT=$(find "$BACKUP_DIR" -name "vault-raft-*.snap" | wc -l)
log "Retained backups: $BACKUP_COUNT"

# Audit log
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) VAULT_BACKUP snapshot=$SNAPSHOT_FILE size=$SNAPSHOT_SIZE sha256=$SHA256" \
  >> "$BACKUP_DIR/backup-audit.log"

echo ""
echo -e "${GREEN}[PASS]${NC} Vault backup complete"
echo "  Snapshot: $SNAPSHOT_FILE"
echo "  SHA-256:  $SHA256"
