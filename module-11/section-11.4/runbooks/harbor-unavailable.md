# Runbook: Harbor Unavailable

**Last reviewed:** YYYY-MM-DD (review at least every 6 months and after every Harbor version change)

**Symptom:** `HarborDown` alert. Docker push/pull fails. CI/CD pipelines cannot pull images.

**Severity:** P1 if all deployments are blocked; P2 if the impact is limited.

---

## 1. Diagnosis (3 minutes)

```bash
# Basic availability
curl -sf https://harbor.internal.company.local/api/v2.0/ping
# Expected: "Pong"

# Component status via the API
curl -sf https://harbor.internal.company.local/api/v2.0/health | python3 -m json.tool

# Harbor containers that are not running
docker ps -a --filter name=harbor --format '{{.Names}}\t{{.Status}}' | grep -v "Up"

# Logs of the key components
docker logs harbor-core --tail=50 2>&1 | grep -i "error\|fatal\|panic"
docker logs harbor-db   --tail=30 2>&1 | grep -i "error\|fatal"
docker logs nginx       --tail=30 2>&1 | grep -i "error\|502\|503"
```

**Typical causes:**
- `harbor-core` crashed — OOM or database error
- `harbor-db` (PostgreSQL) unavailable
- Disk full (`/data/harbor`)
- TLS certificate expired

---

## 2. Action: Restart

```bash
cd /opt/harbor    # or your Harbor installation directory

# Restart all components
docker compose down && docker compose up -d

# Wait for readiness (up to 60 seconds)
for i in $(seq 1 12); do
  curl -sf https://harbor.internal.company.local/api/v2.0/ping && break
  sleep 5
done

# Post-restart check (section 3.1)
bash harbor-health-check.sh
```

---

## 3. If the Disk Is Full

```bash
# Check usage
df -h /data/harbor

# Immediate relief: run garbage collection (section 11.3)
bash harbor-gc.sh

# If GC is not enough, find images nobody pulls and remove them deliberately
curl -sf -u admin:PASSWORD \
  "https://harbor.internal.company.local/api/v2.0/repositories?page_size=100" | \
  python3 -m json.tool | grep -i "pull_count\|name"
```

See also `disk-full.md`.

---

## 4. If the TLS Certificate Has Expired

```bash
# Check the certificate dates
openssl s_client -connect harbor.internal.company.local:443 </dev/null 2>/dev/null | \
  openssl x509 -noout -dates

# Reissue through Vault PKI, if configured (section 8.3)
bash issue-service-cert-vault.sh harbor

# Or replace the certificate manually and restart nginx
cp new-cert.crt /opt/harbor/data/cert/harbor.crt
cp new-cert.key /opt/harbor/data/cert/harbor.key
docker compose restart nginx
```

---

## 5. Resolution Criteria

- `curl -sf https://harbor.internal.company.local/api/v2.0/ping` returns `Pong`
- `docker pull harbor.internal.company.local/library/alpine:3.19` succeeds
- The `HarborDown` alert has resolved in Alertmanager

---

## 6. Escalation

If recovery has not succeeded within 30 minutes:
- Activate the standby Harbor instance (if active-standby replication is configured, section 3.4)
- Contact the Harbor system owner (see the contact register)
- For P1: notify the ISSO and management

---

## 7. Post-Incident Review

Record in `incident-report-template.md`:
- The component that failed
- The cause (OOM, disk, certificate, database)
- Duration of unavailability and impact on pipelines
