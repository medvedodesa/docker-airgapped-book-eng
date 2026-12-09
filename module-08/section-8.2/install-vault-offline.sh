#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./vault-bundle}"
INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"
VAULT_DATA="${VAULT_DATA:-/var/lib/vault}"
VAULT_CONFIG="${VAULT_CONFIG:-/etc/vault.d}"
VAULT_LOG="${VAULT_LOG:-/var/log/vault}"
VAULT_USER="${VAULT_USER:-vault}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

VAULT_BIN=$(find "$BUNDLE_DIR" -name "vault" -type f 2>/dev/null | head -1 || true)
[ -z "$VAULT_BIN" ] && fail "vault binary not found in $BUNDLE_DIR"

log "=== Vault Offline Installation ==="
log "Bundle: $BUNDLE_DIR"

# Verify checksum
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  log "Verifying bundle integrity..."
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet || fail "Bundle integrity check FAILED"
  popd > /dev/null
fi

log "Vault version: $(file "$VAULT_BIN" | grep -o 'ELF\|PE32\|Mach' || echo 'binary')"

# Install binary
install -m 0755 -o root -g root "$VAULT_BIN" "$INSTALL_DIR/vault"

# Create vault user (system account, no login shell)
if ! id "$VAULT_USER" &>/dev/null 2>&1; then
  useradd --system --home "$VAULT_DATA" --shell /bin/false \
    --comment "HashiCorp Vault" "$VAULT_USER"
  log "User created: $VAULT_USER"
fi

# Create directories with correct ownership
for dir in "$VAULT_DATA" "$VAULT_CONFIG" "$VAULT_LOG"; do
  mkdir -p "$dir"
  chown "$VAULT_USER:$VAULT_USER" "$dir"
  chmod 750 "$dir"
done

# Generate base config
cat > "$VAULT_CONFIG/vault.hcl" << EOF
# Vault configuration — air-gapped enclave
# Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)

ui = true

storage "raft" {
  path    = "$VAULT_DATA/raft"
  node_id = "$(hostname)"

  retry_join {
    leader_api_addr = "https://$(hostname):8200"
  }
}

listener "tcp" {
  address       = "0.0.0.0:8200"
  tls_cert_file = "/etc/vault.d/tls/vault.crt"
  tls_key_file  = "/etc/vault.d/tls/vault.key"
  tls_min_version = "tls12"
  tls_cipher_suites = "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384"
}

api_addr     = "https://$(hostname):8200"
cluster_addr = "https://$(hostname):8201"
log_level    = "info"
log_file     = "$VAULT_LOG/vault.log"
EOF

mkdir -p "$VAULT_CONFIG/tls"
chown -R "$VAULT_USER:$VAULT_USER" "$VAULT_CONFIG"

# Set capability for Vault to use mlock (avoid swapping sensitive data)
if command -v setcap &>/dev/null; then
  setcap cap_ipc_lock=+ep "$INSTALL_DIR/vault"
  log "mlock capability set"
fi

log "Vault installed: $($INSTALL_DIR/vault version)"
log "Config: $VAULT_CONFIG/vault.hcl"
log ""
echo -e "${YELLOW}[NEXT]${NC} 1. Copy TLS certs to $VAULT_CONFIG/tls/"
echo -e "${YELLOW}[NEXT]${NC} 2. Run setup-vault-systemd.sh"
echo -e "${YELLOW}[NEXT]${NC} 3. Run init-vault-cluster.sh"
