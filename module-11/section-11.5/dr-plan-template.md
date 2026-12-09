# Disaster Recovery Plan (Contingency Plan Annex)

**Organization:** [Organization name]  
**System:** Air-gapped Docker infrastructure — [system name / authorization boundary]  
**FISMA impact level:** Low / Moderate / High  
**Document version:** 1.0  
**Last updated:** YYYY-MM-DD  
**Owner:** [Name, title, contact]  
**Approved by (system owner):** [Name, date]  

This annex documents recovery objectives and procedures for the Contingency Plan required by NIST SP 800-53 CP-2 (see C-11.5-1).

---

## 1. Recovery Objectives

| Component | RTO (max downtime) | RPO (max data loss) |
|-----------|--------------------|---------------------|
| Vault (secrets) | 2 hours | 24 hours (daily snapshot) |
| Harbor (image registry) | 4 hours | 24 hours |
| GitLab (code and CI/CD) | 8 hours | 24 hours |
| Application databases | 2 hours | 1 hour (hourly dump) |
| Prometheus/Grafana | 4 hours | 7 days (historical metrics are not critical) |

If an objective cannot be met with the current infrastructure, record the gap and the accepted risk in the POA&M.

---

## 2. Infrastructure Description

### Hosts

| Host | IP | Role | OS |
|------|----|------|----|
| server01 | 10.0.0.1 | GitLab, Prometheus | RHEL 9 |
| server02 | 10.0.0.2 | Harbor, Nexus | RHEL 9 |
| server03 | 10.0.0.3 | Vault (leader) | RHEL 9 |
| server04 | 10.0.0.4 | Vault (standby) | RHEL 9 |
| server05 | 10.0.0.5 | Applications | RHEL 9 |

*Update this table whenever the infrastructure changes.*

### Component Dependencies

```
DNS / Network
  └── Vault (secrets and PKI)
        └── Harbor (registry + TLS from Vault)
              └── Databases (credentials from Vault)
                    └── Application services
                          └── GitLab (not critical for production)
```

---

## 3. Backup Locations

| Type | Location | Schedule | Retention |
|------|----------|----------|-----------|
| Vault snapshot | /opt/backups/vault/ (server) | Daily 01:00 | 30 days |
| Vault snapshot | /media/backup-usb (offline, encrypted) | Weekly | 3 months |
| Harbor PostgreSQL dump | /opt/backups/harbor/ | Daily 02:00 | 14 days |
| Harbor blob data | /opt/backups/harbor-data/ | Weekly | 4 weeks |
| GitLab backup | /var/opt/gitlab/backups/ | Daily 03:00 | 7 days |
| Application PostgreSQL dump | /opt/backups/postgres/ | Hourly | 7 days |

**Physical location of offline media** (must be separate from the primary server room):  
[Address, building, room, responsible person]

---

## 4. Recovery Procedures

### Scenario 1: Single host failure

1. Reinstall the OS on a replacement host (installation media from the offline kit)
2. Install Docker: `bash install-docker-rpm.sh` (RHEL) or `bash install-docker-deb.sh` (Ubuntu/Debian) — section 2.2
3. Restore the component's data from backup
4. Point DNS / the load balancer at the new host

### Scenario 2: Loss of the whole site (fire, flood)

1. Retrieve the offline media from the backup storage location
2. Bring up base infrastructure on the alternate hosts (DNS first)
3. Run: `bash full-restore-procedure.sh /media/backup-usb/latest` — order: DNS → Vault → Harbor → databases → services → GitLab
4. Unseal Vault (requires the key custodian quorum)
5. Verify: `bash morning-check.sh`

### Scenario 3: Data corruption

1. Determine when the corruption occurred (logs, Grafana)
2. Choose a restore point from before the corruption
3. Restore the affected component, e.g. a database: `bash restore-postgres.sh /opt/backups/postgres/<dump>.sql.gz <database>`

---

## 5. Contacts

| Role | Name | Phone | Out-of-band contact |
|------|------|-------|---------------------|
| IT operations lead | [Name] | [Phone] | [email / personal phone] |
| ISSO | [Name] | [Phone] | [email / personal phone] |
| Key custodian 1 | [Name] | [Phone] | — |
| Key custodian 2 | [Name] | [Phone] | — |
| Key custodian 3 | [Name] | [Phone] | — |

---

## 6. Plan Tests (CP-4)

| Date | Test type | Result | Actual RTO | Issues | Plan updated |
|------|-----------|--------|------------|--------|--------------|
| YYYY-MM-DD | Initial test | — | — | — | No |

Run `dr-test.sh` and record each test here.

---

## 7. Where This Document Is Kept

The plan must be readable without internet access and without the primary infrastructure:

- Git repository inside the enclave: `git.internal.company.local/ops/dr-plan`
- Offline media: `/media/backup-usb/docs/dr-plan.pdf`
- With key personnel: encrypted PDF on an approved device

*Update after every infrastructure change.*
