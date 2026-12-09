#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

BACKUP_DIR="${1:-}"
DRY_RUN="${DRY_RUN:-false}"
REPORT_DIR="${REPORT_DIR:-/var/log/dr-restore}"
RTO_MINUTES="${RTO_MINUTES:-240}"  # 4 hours default RTO

usage() {
  echo "Usage: $0 <backup-directory>"
  echo "  Full infrastructure restore from backup."
  echo "  DRY_RUN=true to validate without making changes."
  exit 1
}
[ -z "$BACKUP_DIR" ] || [ ! -d "$BACKUP_DIR" ] && usage

mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/full-restore-$(date +%Y%m%d%H%M%S).txt"
TOTAL_START=$(date +%s)
STEP=0; ERRORS=0
declare -A STEP_TIMES

log()  { echo -e "${GREEN}[Step $STEP | $(date +%T)]${NC} $1" | tee -a "$REPORT"; }
fail() { echo -e "${RED}[FAIL $STEP | $(date +%T)]${NC} $1" | tee -a "$REPORT"; ((ERRORS++)); }
warn() { echo -e "${YELLOW}[WARN $STEP | $(date +%T)]${NC} $1" | tee -a "$REPORT"; }

next_step() {
  local name="$1"
  ((STEP++))
  T_START=$(date +%s)
  echo "" | tee -a "$REPORT"
  echo "══════════════════════════════════════" | tee -a "$REPORT"
  log "STEP $STEP: $name"
  echo "══════════════════════════════════════" | tee -a "$REPORT"
}

end_step() {
  STEP_TIMES["step_${STEP}"]=$(( $(date +%s) - T_START ))
  log "Step $STEP completed in ${STEP_TIMES[step_${STEP}]}s"
}

echo "=== Full Infrastructure Restore Procedure ===" | tee -a "$REPORT"
echo "Backup: $BACKUP_DIR | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ) | RTO: ${RTO_MINUTES}min" | tee -a "$REPORT"
echo "DRY_RUN: $DRY_RUN" | tee -a "$REPORT"

# STEP 1: DNS / CoreDNS
next_step "DNS Resolution"
if command -v systemctl &>/dev/null && systemctl is-active --quiet coredns 2>/dev/null; then
  echo -e "$PASS CoreDNS: already running"
else
  DNS_CONFIG=$(find "$BACKUP_DIR" -name "coredns*" -o -path "*/coredns/*" 2>/dev/null | head -1 || true)
  if [ -n "$DNS_CONFIG" ] && [ "$DRY_RUN" = "false" ]; then
    systemctl start coredns 2>/dev/null || warn "Cannot start CoreDNS — check config"
  else
    warn "CoreDNS: start manually or restore from config backup"
  fi
fi
# Verify DNS works
if getent hosts harbor.internal &>/dev/null 2>&1; then
  echo -e "$PASS DNS: harbor.internal resolves"
else
  warn "DNS: harbor.internal not resolving — update /etc/hosts if needed"
fi
end_step

# STEP 2: Vault
next_step "Vault Unsealing"
VAULT_SNAP=$(find "$BACKUP_DIR" -name "vault-raft*.snap" 2>/dev/null | sort | tail -1 || true)
if [ -n "$VAULT_SNAP" ]; then
  echo -e "$PASS Vault snapshot found: $(basename "$VAULT_SNAP")"
  if systemctl is-active --quiet vault 2>/dev/null; then
    echo -e "$PASS Vault service: running"
    VAULT_SEALED=$(curl -sk "${VAULT_ADDR:-https://vault.internal:8200}/v1/sys/health" 2>/dev/null | \
      python3 -c "import json,sys; print(json.load(sys.stdin).get('sealed',True))" 2>/dev/null || echo "true")
    if [ "$VAULT_SEALED" = "True" ] || [ "$VAULT_SEALED" = "true" ]; then
      warn "Vault is sealed — unseal with key shares before proceeding"
      warn "  vault operator unseal <key1>"
      warn "  vault operator unseal <key2>"
      warn "  vault operator unseal <key3>"
    else
      echo -e "$PASS Vault: unsealed"
    fi
  else
    warn "Vault not running — start with: systemctl start vault"
    [ "$DRY_RUN" = "false" ] && systemctl start vault 2>/dev/null || true
  fi
else
  warn "Vault snapshot not found in backup — Vault may need manual re-initialization"
fi
end_step

# STEP 3: Harbor (PostgreSQL + Blobs)
next_step "Harbor Registry Restore"
PG_DUMP=$(find "$BACKUP_DIR" -name "postgres*.sql.gz" 2>/dev/null | sort | tail -1 || true)
HARBOR_BLOBS=$(find "$BACKUP_DIR" -name "harbor-blobs*.tar.gz" 2>/dev/null | sort | tail -1 || true)

if [ -n "$PG_DUMP" ]; then
  echo -e "$PASS PostgreSQL dump: $(basename "$PG_DUMP")"
  if [ "$DRY_RUN" = "false" ]; then
    log "Restoring Harbor PostgreSQL..."
    "$(dirname "$0")/../section-11.1/restore-postgres.sh" "$PG_DUMP" "registry" 2>&1 | \
      tail -10 | tee -a "$REPORT" || warn "PostgreSQL restore had warnings — verify row counts"
  fi
else
  warn "No PostgreSQL dump found"
fi

if [ -n "$HARBOR_BLOBS" ]; then
  echo -e "$PASS Harbor blob archive: $(basename "$HARBOR_BLOBS")"
  if [ "$DRY_RUN" = "false" ]; then
    log "Extracting Harbor blob storage..."
    tar -xzf "$HARBOR_BLOBS" -C / 2>/dev/null && \
      echo -e "$PASS Harbor blobs extracted" || warn "Blob extraction had errors"
  fi
fi

# Start Harbor
if [ "$DRY_RUN" = "false" ]; then
  HARBOR_DIR=$(find /opt /data -name "docker-compose.yml" -path "*/harbor/*" 2>/dev/null | head -1 | xargs dirname 2>/dev/null || echo "")
  if [ -n "$HARBOR_DIR" ]; then
    docker compose -f "$HARBOR_DIR/docker-compose.yml" up -d 2>/dev/null | tail -5
    log "Harbor started"
  fi
fi
end_step

# STEP 4: Databases (other services)
next_step "Service Databases"
log "Waiting for PostgreSQL to accept connections..."
RETRIES=15
while ! pg_isready -h "${PG_HOST:-localhost}" -U "${PG_USER:-postgres}" &>/dev/null 2>&1 && \
      [ "$RETRIES" -gt 0 ]; do
  sleep 5; ((RETRIES--))
done
[ "$RETRIES" -gt 0 ] && echo -e "$PASS PostgreSQL: accepting connections" || \
  warn "PostgreSQL not ready — continue manually"
end_step

# STEP 5: Application Services
next_step "Application Services"
COMPOSE_FILES=$(find /opt /srv -name "docker-compose.yml" ! -path "*/harbor/*" ! -path "*/monitoring/*" 2>/dev/null | head -10)
if [ -n "$COMPOSE_FILES" ] && [ "$DRY_RUN" = "false" ]; then
  while IFS= read -r cf; do
    log "Starting: $cf"
    docker compose -f "$cf" up -d 2>/dev/null | tail -3 || warn "Could not start $cf"
  done <<< "$COMPOSE_FILES"
fi
end_step

# STEP 6: GitLab
next_step "GitLab Restore"
GITLAB_BACKUP=$(find "$BACKUP_DIR" -name "*gitlab_backup.tar" 2>/dev/null | sort | tail -1 || true)
GITLAB_SECRETS="$BACKUP_DIR/$(ls "$BACKUP_DIR" | grep "gitlab-secrets" | tail -1 2>/dev/null || echo "")"

if [ -n "$GITLAB_BACKUP" ] && command -v gitlab-rake &>/dev/null; then
  BACKUP_NAME=$(basename "$GITLAB_BACKUP" | sed 's/_gitlab_backup.tar//')
  log "GitLab backup: $BACKUP_NAME"
  [ -n "$GITLAB_SECRETS" ] && [ -f "$GITLAB_SECRETS" ] && \
    cp "$GITLAB_SECRETS" /etc/gitlab/gitlab-secrets.json && \
    echo -e "$PASS gitlab-secrets.json restored"
  if [ "$DRY_RUN" = "false" ]; then
    cp "$GITLAB_BACKUP" /var/opt/gitlab/backups/
    gitlab-ctl stop puma sidekiq 2>/dev/null || true
    gitlab-rake gitlab:backup:restore BACKUP="$BACKUP_NAME" force=yes 2>&1 | tail -20 | tee -a "$REPORT"
    gitlab-ctl reconfigure && gitlab-ctl start
    log "GitLab restore complete"
  fi
else
  warn "GitLab backup not found or GitLab not installed"
fi
end_step

# Final health checks
next_step "Post-Restore Health Verification"
SERVICES=("harbor.internal:443" "vault.internal:8200" "gitlab.internal:443")
for svc in "${SERVICES[@]}"; do
  HTTP=$(curl -sk --max-time 5 -o /dev/null -w "%{http_code}" "https://$svc" 2>/dev/null || echo "000")
  if [[ "$HTTP" =~ ^[23] ]]; then
    echo -e "$PASS $svc: HTTP $HTTP"
  else
    warn "$svc: HTTP $HTTP — may still be starting"
  fi
done
end_step

TOTAL_DURATION=$(( $(date +%s) - TOTAL_START ))
TOTAL_MINUTES=$(( TOTAL_DURATION / 60 ))

echo "" | tee -a "$REPORT"
echo "═══════════════════════════════════════" | tee -a "$REPORT"
echo -e "${GREEN}=== Restore Complete ===${NC}" | tee -a "$REPORT"
echo "Total time:  ${TOTAL_MINUTES}min ${TOTAL_DURATION}s" | tee -a "$REPORT"
echo "RTO target:  ${RTO_MINUTES}min" | tee -a "$REPORT"
echo "Errors:      $ERRORS" | tee -a "$REPORT"
echo "Report:      $REPORT" | tee -a "$REPORT"
[ "$TOTAL_MINUTES" -le "$RTO_MINUTES" ] && \
  echo -e "$PASS RTO met: ${TOTAL_MINUTES}min ≤ ${RTO_MINUTES}min" | tee -a "$REPORT" || \
  echo -e "$WARN RTO exceeded: ${TOTAL_MINUTES}min > ${RTO_MINUTES}min" | tee -a "$REPORT"

[ "$ERRORS" -gt 0 ] && exit 1 || exit 0
