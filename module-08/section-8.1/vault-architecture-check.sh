#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

VAULT_ADDR="${VAULT_ADDR:-https://vault.internal:8200}"
VAULT_TOKEN="${VAULT_TOKEN:-}"
FINDINGS=0

echo "=== Vault Architecture Check ==="
echo "Vault: $VAULT_ADDR | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

CURL="curl -sk --max-time 10"
[ -n "$VAULT_TOKEN" ] && TOKEN_HEADER="-H X-Vault-Token:$VAULT_TOKEN" || TOKEN_HEADER=""

# Check 1: Connectivity and health
echo "--- Check 1: Vault Health Status ---"
HEALTH=$($CURL "$VAULT_ADDR/v1/sys/health" 2>/dev/null || echo "{}")
INITIALIZED=$(echo "$HEALTH" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('initialized',False))" 2>/dev/null || echo "false")
SEALED=$(echo "$HEALTH" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('sealed',True))" 2>/dev/null || echo "true")
VERSION=$(echo "$HEALTH" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('version','unknown'))" 2>/dev/null || echo "unknown")
HA_ENABLED=$(echo "$HEALTH" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('replication_dr_mode','disabled'))" 2>/dev/null || echo "unknown")

echo "  Version: $VERSION"
if [ "$INITIALIZED" = "True" ] || [ "$INITIALIZED" = "true" ]; then
  echo -e "$PASS Vault: initialized"
else
  echo -e "$FAIL Vault: not initialized"; ((FINDINGS++))
fi
if [ "$SEALED" = "False" ] || [ "$SEALED" = "false" ]; then
  echo -e "$PASS Vault: unsealed"
else
  echo -e "$FAIL Vault: SEALED — operations are not possible"; ((FINDINGS++))
fi

[ -z "$VAULT_TOKEN" ] && { echo -e "$WARN VAULT_TOKEN not set — skipping authenticated checks"; exit "$FINDINGS"; }

# Check 2: Active auth methods
echo ""
echo "--- Check 2: Authentication Methods ---"
AUTH_METHODS=$($CURL $TOKEN_HEADER "$VAULT_ADDR/v1/sys/auth" 2>/dev/null || echo "{}")
echo "$AUTH_METHODS" | python3 -c "
import json,sys
d=json.load(sys.stdin)
if 'errors' in d:
    print('  Cannot list auth methods — check token permissions')
else:
    for path, info in d.items():
        atype=info.get('type','?')
        desc=info.get('description','')
        print(f'  {path}: {atype} ({desc})')
" 2>/dev/null || echo "  Cannot retrieve auth methods"

# Check 3: Enabled secrets engines
echo ""
echo "--- Check 3: Secrets Engines ---"
ENGINES=$($CURL $TOKEN_HEADER "$VAULT_ADDR/v1/sys/mounts" 2>/dev/null || echo "{}")
echo "$ENGINES" | python3 -c "
import json,sys
d=json.load(sys.stdin)
if 'errors' in d:
    print('  Cannot list engines — check token permissions')
else:
    for path, info in d.items():
        etype=info.get('type','?')
        print(f'  {path}: {etype}')
" 2>/dev/null || echo "  Cannot retrieve engines"

# Check 4: Audit log enabled
echo ""
echo "--- Check 4: Audit Logging ---"
AUDIT=$($CURL $TOKEN_HEADER "$VAULT_ADDR/v1/sys/audit" 2>/dev/null || echo "{}")
AUDIT_COUNT=$(echo "$AUDIT" | python3 -c "
import json,sys
d=json.load(sys.stdin)
if 'errors' in d: print(0)
else: print(len([k for k in d if not k.startswith('_')]))
" 2>/dev/null || echo "0")

if [ "$AUDIT_COUNT" -gt 0 ]; then
  echo -e "$PASS Audit logging: $AUDIT_COUNT device(s) configured"
else
  echo -e "$FAIL Audit logging: not configured — required for FISMA/DoD compliance"
  ((FINDINGS++))
fi

# Check 5: Raft storage (HA)
echo ""
echo "--- Check 5: Storage Backend ---"
STATUS=$($CURL $TOKEN_HEADER "$VAULT_ADDR/v1/sys/storage/raft/configuration" 2>/dev/null || echo "{}")
if echo "$STATUS" | grep -q "peers\|servers"; then
  PEERS=$(echo "$STATUS" | python3 -c "
import json,sys
d=json.load(sys.stdin)
servers=d.get('data',{}).get('config',{}).get('servers',[])
print(len(servers))
" 2>/dev/null || echo "0")
  echo -e "$PASS Raft cluster: $PEERS node(s)"
else
  echo -e "$WARN Raft not configured or not accessible — single node or non-HA deployment"
fi

echo ""
echo "=== Summary ==="
echo "Findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
