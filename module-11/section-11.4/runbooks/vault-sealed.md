# Runbook: Vault Sealed

**Last reviewed:** YYYY-MM-DD (review at least every 6 months and after every Vault version change)

**Symptom:** `VaultSealed` alert from Alertmanager (`vault_core_unsealed == 0`). Services cannot obtain secrets and fail to start.

**Severity:** P1 — Critical. Immediate response. Escalate to the ISSO and management at 30 minutes if not contained.

---

## 1. Diagnosis (2 minutes)

```bash
# Check Vault status
curl -s https://vault.internal.company.local:8200/v1/sys/health | python3 -m json.tool

# Expected response when sealed:
# {"sealed": true, "initialized": true, ...}

# Check that the process is running
systemctl status vault
# or
docker ps | grep vault
```

**Possible causes:**
- Planned host restart or upgrade
- Unplanned restart of the Vault process
- Vault sealed itself after an internal error

---

## 2. Action: Unseal

### Assemble the key custodian quorum

Unsealing requires **N of M custodians** (typically 3 of 5). Check the key custodian register.

```bash
# Each custodian enters their own key share
# RUN SEQUENTIALLY, ONCE PER CUSTODIAN
vault operator unseal
# Unseal Key (will be hidden): <share_1>

# Check progress after each entry
vault status
# Unseal Progress: 1/3, 2/3 ... then "Sealed: false"
```

### Verify after unsealing

```bash
# Status must show "sealed": false
curl -s https://vault.internal.company.local:8200/v1/sys/health | python3 -m json.tool

# Confirm audit devices are still enabled
vault audit list

# Confirm services can read secrets
vault kv get secret/prod/harbor/admin-password
```

---

## 3. Verify Services After Recovery

```bash
# List containers that are not in the "Up" state
docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -v "Up"

# Restart services that did not come up
docker compose restart <service>

# Prometheus: vault_core_unsealed must be 1
curl -s "http://prometheus.internal:9090/api/v1/query?query=vault_core_unsealed" | python3 -m json.tool
```

---

## 4. Resolution Criteria

- `vault_core_unsealed = 1` in Prometheus
- The `VaultSealed` alert has resolved in Alertmanager
- All dependent services are running: `docker ps -a --format '{{.Names}}\t{{.Status}}' | grep -v "Up"` returns nothing

---

## 5. Escalation

If the quorum cannot be assembled (custodians unavailable):
- Call the security officer / ISSO (see the contact register)
- Follow the emergency procedure in section 8.2 and the custodian register; root token regeneration (`generate-root-token.sh`, section 8.6) also requires a quorum of key shares

Custodian availability is a precondition for recovery. Verify it quarterly as part of the on-call checklist, not during an incident.

---

## 6. Post-Incident Review

Record in `incident-report-template.md`:
- Detection and resolution times
- Why Vault was sealed
- Duration of service unavailability
- Number of custodians who took part in unsealing
