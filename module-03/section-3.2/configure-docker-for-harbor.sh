#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_CA_CERT="${HARBOR_CA_CERT:-/etc/harbor/certs/ca.crt}"
HARBOR_PORT="${HARBOR_PORT:-443}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
FAILURES=0

log() { echo -e "$1"; }

log "=== Configure Docker Host to Trust Harbor ==="
log "Harbor: $HARBOR_HOST:$HARBOR_PORT"
log "CA cert: $HARBOR_CA_CERT"
log ""

# Install CA cert
log "--- Installing Harbor CA Certificate ---"
DOCKER_CERT_DIR="/etc/docker/certs.d/$HARBOR_HOST:$HARBOR_PORT"
mkdir -p "$DOCKER_CERT_DIR"

if [ -f "$HARBOR_CA_CERT" ]; then
  cp "$HARBOR_CA_CERT" "$DOCKER_CERT_DIR/ca.crt"
  log "$PASS CA cert installed: $DOCKER_CERT_DIR/ca.crt"
else
  log "$WARN CA cert not found at $HARBOR_CA_CERT"
  log "  Attempting to fetch from Harbor..."
  if openssl s_client -connect "$HARBOR_HOST:$HARBOR_PORT" -showcerts \
    </dev/null 2>/dev/null | \
    openssl x509 -outform PEM > "$DOCKER_CERT_DIR/ca.crt" 2>/dev/null; then
    log "$PASS CA cert fetched from Harbor TLS handshake"
  else
    log "$FAIL Cannot obtain Harbor CA cert — provide HARBOR_CA_CERT path"
    ((FAILURES++))
  fi
fi

# Install CA for system trust (for Skopeo and other tools)
if [ -f "$DOCKER_CERT_DIR/ca.crt" ]; then
  if [ -d /etc/pki/ca-trust/source/anchors ]; then
    cp "$DOCKER_CERT_DIR/ca.crt" "/etc/pki/ca-trust/source/anchors/harbor-ca.crt"
    update-ca-trust 2>/dev/null && log "$PASS System CA trust updated (RHEL)"
  elif [ -d /usr/local/share/ca-certificates ]; then
    cp "$DOCKER_CERT_DIR/ca.crt" "/usr/local/share/ca-certificates/harbor-ca.crt"
    update-ca-certificates 2>/dev/null && log "$PASS System CA trust updated (Debian)"
  fi
fi

# Verify TLS connection
log ""
log "--- Verify TLS Connection ---"
if openssl s_client -connect "$HARBOR_HOST:$HARBOR_PORT" \
  -CAfile "$DOCKER_CERT_DIR/ca.crt" </dev/null 2>/dev/null | grep -q "Verify return code: 0"; then
  log "$PASS TLS verification: certificate chain valid"
else
  log "$WARN TLS verification failed — certificate may be untrusted or hostname mismatch"
  ((FAILURES++))
fi

# Docker login test
log ""
log "--- Docker Login Test ---"
if [ -n "$HARBOR_PASSWORD" ]; then
  if echo "$HARBOR_PASSWORD" | docker login "$HARBOR_HOST" \
    -u "$HARBOR_USER" --password-stdin 2>&1; then
    log "$PASS docker login: success"
    docker logout "$HARBOR_HOST" &>/dev/null 2>&1 || true
  else
    log "$FAIL docker login failed — verify credentials and CA cert"
    ((FAILURES++))
  fi
else
  log "$WARN HARBOR_PASSWORD not set — skipping login test"
fi

log ""
log "=== Summary ==="
[ "$FAILURES" -eq 0 ] && log "$PASS Docker host configured for Harbor" || \
  log "$FAIL $FAILURES issue(s) — review CA cert and connectivity"
exit "$FAILURES"
