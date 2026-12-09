#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
SSH_PATH="${SSH_PATH:-ssh}"
ALLOWED_USERS="${ALLOWED_USERS:-*}"
DEFAULT_USER="${DEFAULT_USER:-ec2-user}"
TTL="${TTL:-30m}"
TARGET_HOSTS="${TARGET_HOSTS:-}"  # space-separated hosts to configure

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }
export VAULT_ADDR VAULT_TOKEN

echo "=== Vault SSH Secrets Engine Setup ==="

# Enable SSH engine
vault secrets enable -path="$SSH_PATH" ssh 2>/dev/null || echo "$SSH_PATH/ already enabled"

# Generate CA key pair
CA_KEY=$(vault write -format=json "$SSH_PATH/config/ca" generate_signing_key=true 2>/dev/null | \
  python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('public_key',''))" 2>/dev/null || echo "")

if [ -z "$CA_KEY" ]; then
  # CA may already exist — get public key
  CA_KEY=$(vault read -format=json "$SSH_PATH/config/ca" 2>/dev/null | \
    python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('data',{}).get('public_key',''))" 2>/dev/null || echo "")
fi

if [ -n "$CA_KEY" ]; then
  echo -e "${GREEN}[PASS]${NC} SSH CA configured"
  CA_FILE="/etc/ssh/vault-ca.pub"
  echo "$CA_KEY" > "$CA_FILE"
  echo "CA public key: $CA_FILE"
fi

# Create role for operator access
vault write "$SSH_PATH/roles/operator" \
  key_type=ca \
  allowed_users="$ALLOWED_USERS" \
  default_user="$DEFAULT_USER" \
  ttl="$TTL" \
  max_ttl="4h" \
  allow_host_certificates=false \
  allowed_extensions="permit-pty,permit-user-rc" 2>/dev/null

echo -e "${GREEN}[PASS]${NC} Role created: operator (TTL: $TTL)"

# Configure target hosts to trust Vault CA
if [ -n "$TARGET_HOSTS" ] && [ -n "$CA_KEY" ]; then
  echo ""
  echo "--- Configuring Target Hosts ---"
  for host in $TARGET_HOSTS; do
    echo -e "${YELLOW}[INFO]${NC} Configuring $host..."
    ssh -o BatchMode=yes -o ConnectTimeout=5 "root@$host" "
      echo '$CA_KEY' > /etc/ssh/vault-ca.pub
      grep -q 'TrustedUserCAKeys' /etc/ssh/sshd_config || \
        echo 'TrustedUserCAKeys /etc/ssh/vault-ca.pub' >> /etc/ssh/sshd_config
      systemctl reload sshd 2>/dev/null || service ssh reload 2>/dev/null
      echo CONFIGURED
    " 2>/dev/null && echo -e "${GREEN}[PASS]${NC} $host: configured" || \
      echo -e "${YELLOW}[WARN]${NC} $host: could not configure — do it manually"
  done
fi

echo ""
echo -e "${GREEN}[PASS]${NC} SSH engine ready"
echo "Sign key: vault write ${SSH_PATH}/sign/operator public_key=@~/.ssh/id_rsa.pub"
echo "Usage:    ssh -i signed-cert.pub -i ~/.ssh/id_rsa user@host"
