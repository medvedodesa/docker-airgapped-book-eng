#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FINDINGS=0
REPORT="secrets-exposure-audit-$(hostname)-$(date +%Y%m%d).txt"

log() { echo -e "$1" | tee -a "$REPORT"; }

SECRET_PATTERNS=(
  "password" "passwd" "secret" "token" "api_key" "apikey"
  "private_key" "privatekey" "access_key" "accesskey"
  "AWS_SECRET" "GITHUB_TOKEN" "VAULT_TOKEN" "HARBOR_PASSWORD"
)

log "=== Secrets Exposure Audit ==="
log "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log ""

# Check 1: Container environment variables
log "--- Check 1: Container Environment Variables ---"
if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
  docker ps -q 2>/dev/null | while read -r cid; do
    NAME=$(docker inspect "$cid" --format '{{.Name}}' | sed 's|^/||')
    ENV_VARS=$(docker inspect "$cid" --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null || echo "")

    while IFS= read -r env_line; do
      [ -z "$env_line" ] && continue
      KEY=$(echo "$env_line" | cut -d= -f1)
      for pattern in "${SECRET_PATTERNS[@]}"; do
        if echo "$KEY" | grep -qi "$pattern"; then
          VAL=$(echo "$env_line" | cut -d= -f2-)
          # Mask value but show length
          MASKED="[${#VAL} chars]"
          log "$FAIL Container $NAME: secret in env var $KEY=$MASKED"
          ((FINDINGS++))
        fi
      done
    done <<< "$ENV_VARS"
  done
  [ "$FINDINGS" -eq 0 ] && log "$PASS No secrets found in container environment variables"
fi

# Check 2: docker-compose files
log ""
log "--- Check 2: docker-compose Files ---"
COMPOSE_FILES=$(find /opt /srv /home /root /etc -name "docker-compose*.yml" -o -name "docker-compose*.yaml" 2>/dev/null | head -20)
if [ -n "$COMPOSE_FILES" ]; then
  while IFS= read -r cf; do
    [ -z "$cf" ] && continue
    for pattern in "${SECRET_PATTERNS[@]}"; do
      MATCHES=$(grep -in "$pattern" "$cf" 2>/dev/null | grep -v "^\s*#\|vault\|secret_id\|secretKeyRef" | \
        grep -E "=\s*[A-Za-z0-9+/]{8,}\b|:\s*['\"]?[A-Za-z0-9+/]{8,}" || true)
      if [ -n "$MATCHES" ]; then
        log "$FAIL $cf: potential plaintext secret (pattern: $pattern):"
        echo "$MATCHES" | head -3 | sed 's/\(.\{40\}\).*/\1.../' | tee -a "$REPORT"
        ((FINDINGS++))
      fi
    done
  done <<< "$COMPOSE_FILES"
  [ "$FINDINGS" -eq 0 ] && log "$PASS No plaintext secrets found in compose files"
else
  log "$WARN No docker-compose files found"
fi

# Check 3: Image layer history (spot check running images)
log ""
log "--- Check 3: Image Layer ENV Instructions ---"
IMAGES=$(docker ps --format '{{.Image}}' 2>/dev/null | sort -u | head -10 || echo "")
while IFS= read -r img; do
  [ -z "$img" ] && continue
  HISTORY=$(docker history --no-trunc "$img" 2>/dev/null | grep "ENV\|ARG" || true)
  if [ -n "$HISTORY" ]; then
    while IFS= read -r hline; do
      for pattern in "${SECRET_PATTERNS[@]}"; do
        if echo "$hline" | grep -qi "$pattern"; then
          log "$FAIL Image $img: potential secret in layer: ${hline:0:100}"
          ((FINDINGS++))
        fi
      done
    done <<< "$HISTORY"
  fi
done <<< "$IMAGES"
[ "$FINDINGS" -eq 0 ] && log "$PASS No secrets found in image layer history"

# Check 4: .env files
log ""
log "--- Check 4: .env Files ---"
ENV_FILES=$(find /opt /srv /home /root -name ".env" -o -name "*.env" 2>/dev/null | head -20 || echo "")
while IFS= read -r ef; do
  [ -z "$ef" ] && continue
  for pattern in "${SECRET_PATTERNS[@]}"; do
    if grep -qi "^${pattern}=" "$ef" 2>/dev/null; then
      log "$WARN $ef: contains $pattern — move to Vault"
    fi
  done
done <<< "$ENV_FILES"

log ""
log "=== Summary ==="
log "Findings: $FINDINGS | Report: $REPORT"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
