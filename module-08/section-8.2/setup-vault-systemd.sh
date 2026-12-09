#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

VAULT_CONFIG="${VAULT_CONFIG:-/etc/vault.d}"
VAULT_USER="${VAULT_USER:-vault}"
VAULT_BIN="${VAULT_BIN:-/usr/local/bin/vault}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -f "$VAULT_BIN" ] && fail "Vault binary not found: $VAULT_BIN"

log "=== Vault systemd Service Setup ==="

cat > /etc/systemd/system/vault.service << EOF
[Unit]
Description=HashiCorp Vault — A Tool for Managing Secrets
Documentation=https://www.vaultproject.io/docs/
Requires=network-online.target
After=network-online.target
ConditionFileNotEmpty=$VAULT_CONFIG/vault.hcl

[Service]
Type=notify
User=$VAULT_USER
Group=$VAULT_USER
ProtectSystem=full
ProtectHome=read-only
PrivateTmp=yes
PrivateDevices=yes
SecureBits=keep-caps
AmbientCapabilities=CAP_IPC_LOCK
CapabilityBoundingSet=CAP_SYSLOG CAP_IPC_LOCK
NoNewPrivileges=yes
ExecStart=$VAULT_BIN server -config=$VAULT_CONFIG/vault.hcl
ExecReload=/bin/kill --signal HUP \$MAINPID
KillMode=process
KillSignal=SIGINT
Restart=on-failure
RestartSec=5
TimeoutStopSec=30
StartLimitInterval=60
StartLimitBurst=3
LimitNOFILE=65536
LimitMEMLOCK=infinity
LimitCORE=0

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable vault
systemctl start vault

RETRIES=15
while ! curl -sk --max-time 3 "https://127.0.0.1:8200/v1/sys/health" &>/dev/null 2>&1 && \
      [ "$RETRIES" -gt 0 ]; do
  sleep 2; ((RETRIES--))
done

if systemctl is-active --quiet vault; then
  echo -e "${GREEN}[PASS]${NC} Vault service running"
  log "Check health: curl -sk https://vault.internal:8200/v1/sys/health | python3 -m json.tool"
  log "Run init-vault-cluster.sh to initialize"
else
  echo -e "${RED}[FAIL]${NC} Vault failed to start — check: journalctl -u vault"
  exit 1
fi
