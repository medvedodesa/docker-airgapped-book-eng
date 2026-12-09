#!/usr/bin/env bash
# Generates a Vault Agent Docker Compose sidecar template for KV v2 secret refresh
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

SERVICE_NAME="${1:-myservice}"
VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
SECRET_PATH="${SECRET_PATH:-secret/data/$SERVICE_NAME}"
OUTPUT_DIR="${OUTPUT_DIR:-.}"

echo -e "${GREEN}[INFO]${NC} Generating Vault Agent sidecar config for: $SERVICE_NAME"
mkdir -p "$OUTPUT_DIR"

# Vault Agent config file
cat > "$OUTPUT_DIR/vault-agent.hcl" << EOF
# Vault Agent sidecar configuration
# Refreshes KV v2 secrets and renders them to shared volume

vault {
  address     = "$VAULT_ADDR"
  tls_ca_cert = "/vault-agent/ca.crt"
}

auto_auth {
  method "approle" {
    mount_path = "auth/approle"
    config = {
      role_id_file_path             = "/vault-secrets/role-id"
      secret_id_file_path           = "/vault-secrets/secret-id"
      remove_secret_id_file_after_reading = false
    }
  }

  sink "file" {
    config = {
      path  = "/vault-secrets/.token"
      mode  = 0600
    }
  }
}

# Render application config from KV v2 secrets
template {
  source      = "/vault-agent/app-config.tpl"
  destination = "/shared-secrets/app.env"
  perms       = 0640
  # Signal the app container to reload when secrets change
  command     = "touch /shared-secrets/.reload"

  # Re-render when more than 2/3 of lease TTL has elapsed
  error_on_missing_key = false
}
EOF

# Template for KV v2 secrets
cat > "$OUTPUT_DIR/app-config.tpl" << 'EOF'
{{ with secret "secret/data/myservice" }}
DB_PASSWORD={{ .Data.data.db_password }}
API_KEY={{ .Data.data.api_key }}
INTERNAL_TOKEN={{ .Data.data.internal_token }}
{{ end }}
EOF

# Docker Compose snippet
cat > "$OUTPUT_DIR/docker-compose-vault-sidecar.yml" << EOF
# Add this to your docker-compose.yml to integrate Vault Agent sidecar

version: '3.8'

volumes:
  vault-secrets:  # shared between sidecar and app

services:
  vault-agent:
    image: harbor.internal/infra/vault:latest
    command: agent -config=/vault-agent/vault-agent.hcl
    volumes:
      - ./vault-agent.hcl:/vault-agent/vault-agent.hcl:ro
      - ./app-config.tpl:/vault-agent/app-config.tpl:ro
      - /etc/ssl/certs/vault-ca.crt:/vault-agent/ca.crt:ro
      - vault-secrets:/shared-secrets
      - \${VAULT_ROLE_DIR:-/etc/vault-agent/$SERVICE_NAME}:/vault-secrets
    restart: unless-stopped
    networks:
      - internal

  $SERVICE_NAME:
    image: harbor.internal/app/$SERVICE_NAME:latest
    env_file:
      - /shared-secrets/app.env  # populated by vault-agent
    depends_on:
      - vault-agent
    volumes:
      - vault-secrets:/shared-secrets:ro
    restart: unless-stopped
    networks:
      - internal

networks:
  internal:
    internal: true
EOF

echo -e "${GREEN}[PASS]${NC} Vault Agent sidecar config generated"
echo "  vault-agent.hcl:                 $OUTPUT_DIR/vault-agent.hcl"
echo "  app-config.tpl:                  $OUTPUT_DIR/app-config.tpl"
echo "  docker-compose-vault-sidecar.yml: $OUTPUT_DIR/docker-compose-vault-sidecar.yml"
echo ""
echo -e "${YELLOW}[NEXT]${NC} Write role-id and secret-id to /etc/vault-agent/$SERVICE_NAME/"
