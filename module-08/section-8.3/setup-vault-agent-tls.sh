#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
SERVICE_NAME="${1:-myservice}"
CERT_DIR="${CERT_DIR:-/etc/ssl/services/$SERVICE_NAME}"
AGENT_CONFIG_DIR="${AGENT_CONFIG_DIR:-/etc/vault-agent}"
ROLE="${ROLE:-internal-server}"
TTL="${TTL:-720h}"

[ -z "$VAULT_TOKEN" ] && { echo -e "${RED}[ERROR]${NC} Set VAULT_TOKEN"; exit 1; }

mkdir -p "$AGENT_CONFIG_DIR/$SERVICE_NAME" "$CERT_DIR"

echo -e "${GREEN}[INFO]${NC} Configuring Vault Agent TLS sidecar for: $SERVICE_NAME"

# Vault Agent config for auto-renewal
cat > "$AGENT_CONFIG_DIR/$SERVICE_NAME/agent.hcl" << EOF
# Vault Agent — automatic TLS certificate renewal for $SERVICE_NAME
# Renews certificate when 2/3 of TTL has elapsed

vault {
  address = "$VAULT_ADDR"
  tls_skip_verify = false
}

auto_auth {
  method "approle" {
    mount_path = "auth/approle"
    config = {
      role_id_file_path   = "$AGENT_CONFIG_DIR/$SERVICE_NAME/role-id"
      secret_id_file_path = "$AGENT_CONFIG_DIR/$SERVICE_NAME/secret-id"
      remove_secret_id_file_after_reading = false
    }
  }

  sink "file" {
    config = {
      path = "$AGENT_CONFIG_DIR/$SERVICE_NAME/.vault-token"
      mode = 0600
    }
  }
}

template {
  source      = "$AGENT_CONFIG_DIR/$SERVICE_NAME/cert.tpl"
  destination = "$CERT_DIR/$SERVICE_NAME.crt"
  perms       = 0644
  command     = "systemctl reload $SERVICE_NAME 2>/dev/null || true"
}

template {
  source      = "$AGENT_CONFIG_DIR/$SERVICE_NAME/key.tpl"
  destination = "$CERT_DIR/$SERVICE_NAME.key"
  perms       = 0600
  command     = "systemctl reload $SERVICE_NAME 2>/dev/null || true"
}
EOF

# Certificate template
cat > "$AGENT_CONFIG_DIR/$SERVICE_NAME/cert.tpl" << EOF
{{ with secret "pki_int/issue/$ROLE" "common_name=$SERVICE_NAME" "ttl=$TTL" }}
{{ .Data.certificate }}
{{ .Data.issuing_ca }}
{{ end }}
EOF

# Key template
cat > "$AGENT_CONFIG_DIR/$SERVICE_NAME/key.tpl" << EOF
{{ with secret "pki_int/issue/$ROLE" "common_name=$SERVICE_NAME" "ttl=$TTL" }}
{{ .Data.private_key }}
{{ end }}
EOF

# Systemd unit for Vault Agent sidecar
cat > "/etc/systemd/system/vault-agent-$SERVICE_NAME.service" << EOF
[Unit]
Description=Vault Agent TLS renewal for $SERVICE_NAME
After=vault.service network-online.target

[Service]
Type=simple
User=vault
ExecStart=vault agent -config=$AGENT_CONFIG_DIR/$SERVICE_NAME/agent.hcl
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable "vault-agent-$SERVICE_NAME"

echo -e "${GREEN}[PASS]${NC} Vault Agent configured for $SERVICE_NAME"
echo "  Config:     $AGENT_CONFIG_DIR/$SERVICE_NAME/agent.hcl"
echo "  Certs dir:  $CERT_DIR"
echo ""
echo -e "${YELLOW}[NEXT]${NC} Write role-id and secret-id files, then:"
echo "  systemctl start vault-agent-$SERVICE_NAME"
