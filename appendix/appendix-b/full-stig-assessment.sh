#!/usr/bin/env bash
set -euo pipefail

# Full DISA STIG assessment: runs all available STIG-related checks from
# across the book's scripts and produces a single consolidated finding report.
# Exit code: 0 = no findings, 1 = CAT II findings, 2 = CAT I findings.

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

SCRIPTS_BASE="${SCRIPTS_BASE:-$(dirname "$0")/../..}"
REPORT_DIR="${REPORT_DIR:-/var/log/stig}"
TIMESTAMP=$(date +%Y%m%d%H%M%S)
REPORT="$REPORT_DIR/full-stig-assessment-$(hostname)-$TIMESTAMP.txt"
mkdir -p "$REPORT_DIR"

CAT1_TOTAL=0; CAT2_TOTAL=0; CAT3_TOTAL=0
CHECKS_RUN=0; CHECKS_FAILED=0

log()     { echo -e "$1" | tee -a "$REPORT"; }
section() { log ""; log "${BLUE}╔══ $1 ══╗${NC}"; }
run_check() {
  local label="$1"; local script="$2"; shift 2
  local args=("$@")
  ((CHECKS_RUN++))
  if [ ! -f "$script" ]; then
    log "${YELLOW}[SKIP]${NC} $label — script not found: $script"
    return
  fi
  log "${BLUE}[RUN]${NC}  $label"
  local exit_code=0
  bash "$script" "${args[@]}" 2>&1 | tee -a "$REPORT" || exit_code=$?
  if [ "$exit_code" -ge 2 ]; then
    log "${RED}[CAT I FINDINGS]${NC} Exit code: $exit_code"
    ((CAT1_TOTAL++)); ((CHECKS_FAILED++))
  elif [ "$exit_code" -eq 1 ]; then
    log "${YELLOW}[CAT II FINDINGS]${NC} Exit code: $exit_code"
    ((CAT2_TOTAL++)); ((CHECKS_FAILED++))
  fi
}

{
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║        Full DISA STIG Assessment — $(hostname)               ║"
  echo "╠══════════════════════════════════════════════════════════════╣"
  echo "║  Date:   $(date -u +%Y-%m-%dT%H:%M:%SZ)                     ║"
  echo "║  Scope:  Container Platform SRG + Docker CE STIG             ║"
  echo "║  Host:   $(hostname -f 2>/dev/null || hostname)              ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
} | tee "$REPORT"

# ─── 1. HOST ISOLATION (SRG-APP-000148, SC-7) ─────────────────────────────
section "1. Host Network Isolation (SC-7 / SRG-APP-000148)"
run_check "Network isolation check" \
  "$SCRIPTS_BASE/module-01/section-1.1/check-isolation.sh"

run_check "VLAN vs physical air gap analysis" \
  "$SCRIPTS_BASE/module-01/section-1.1/check-vlan-vs-airgap.sh"

run_check "Network zone isolation test" \
  "$SCRIPTS_BASE/module-12/section-12.3/verify-network-isolation.sh"

# ─── 2. DOCKER DAEMON CONFIGURATION (CIS / STIG Docker) ──────────────────
section "2. Docker Daemon Configuration (CM-6 / CIS Benchmark)"
run_check "Docker STIG automated check (CAT I/II/III)" \
  "$SCRIPTS_BASE/module-12/section-12.2/stig-check-docker.sh"

run_check "Docker daemon.json audit" \
  "$SCRIPTS_BASE/module-02/section-2.3/check-daemon-config.sh"

run_check "Docker Bench for Security (CIS Benchmark)" \
  "$SCRIPTS_BASE/module-05/section-5.2/docker-bench-offline.sh"

# ─── 3. CONTAINER RUNTIME SECURITY (SRG-APP-000131, -000033) ─────────────
section "3. Container Runtime Security (CM-7 / SRG-APP-000131)"
run_check "Container hardening check (privileged, caps, seccomp, mounts)" \
  "$SCRIPTS_BASE/module-05/section-5.2/check-container-hardening.sh"

run_check "Host security audit (socket, mounts, docker group)" \
  "$SCRIPTS_BASE/module-05/section-5.1/security-audit.sh"

run_check "Per-container security audit" \
  "$SCRIPTS_BASE/module-05/section-5.1/audit-containers.sh"

# ─── 4. SELinux / AppArmor (RHEL-08-020010, SRG-APP-000400) ──────────────
section "4. Mandatory Access Control (AU-12 / SRG-APP-000400)"
run_check "SELinux/AppArmor status check" \
  "$SCRIPTS_BASE/module-05/section-5.1/selinux-status-check.sh"

# ─── 5. AUDIT LOGGING (SRG-APP-000065, -000066) ──────────────────────────
section "5. Audit Logging (AU-12 / SRG-APP-000065)"
# Check auditd rules are active for Docker
if command -v auditctl &>/dev/null; then
  DOCKER_RULES=$(auditctl -l 2>/dev/null | grep -c "docker\|containerd\|runc" || echo "0")
  if [ "$DOCKER_RULES" -gt 0 ]; then
    log "${GREEN}[PASS]${NC} auditd: $DOCKER_RULES Docker-related rules active"
  else
    log "${RED}[CAT II]${NC} auditd: no Docker audit rules — run configure-auditd-docker.sh"
    ((CAT2_TOTAL++)); ((CHECKS_FAILED++))
  fi
  ((CHECKS_RUN++))
else
  log "${RED}[CAT II]${NC} auditd not installed — required by STIG"
  ((CAT2_TOTAL++)); ((CHECKS_FAILED++)); ((CHECKS_RUN++))
fi

# ─── 6. IMAGE INTEGRITY AND SCANNING (SRG-APP-000125, -000023) ───────────
section "6. Image Integrity and Vulnerability Scanning (RA-5, SI-7)"
run_check "Trivy database freshness" \
  "$SCRIPTS_BASE/module-12/section-12.1/check-trivy-db-age.sh"

run_check "Harbor access control audit" \
  "$SCRIPTS_BASE/module-03/section-3.3/audit-harbor-access.sh"

run_check "Robot account expiration check" \
  "$SCRIPTS_BASE/module-03/section-3.3/check-robot-account-activity.sh"

# ─── 7. TLS CONFIGURATION (SRG-APP-000080) ───────────────────────────────
section "7. TLS Configuration (SC-8, SC-17 / SRG-APP-000080)"
run_check "TLS audit — all enclave service endpoints" \
  "$SCRIPTS_BASE/module-12/section-12.4/tls-audit.sh"

run_check "Certificate expiry check" \
  "$SCRIPTS_BASE/module-07/section-7.4/check-cert-expiry.sh"

run_check "CRL distribution point accessibility" \
  "$SCRIPTS_BASE/module-08/section-8.3/check-crl-distribution.sh"

# ─── 8. TIME SYNCHRONIZATION (SRG-APP-000380) ────────────────────────────
section "8. Time Synchronization (AU-8 / SRG-APP-000380)"
run_check "NTP synchronization check (≤1s skew)" \
  "$SCRIPTS_BASE/module-01/section-1.3/check-ntp-sync.sh"

# ─── 9. SECRETS EXPOSURE (SRG-APP related / SC-28) ───────────────────────
section "9. Secrets Exposure (SC-28)"
run_check "Secrets exposure audit (env vars, compose files, layers)" \
  "$SCRIPTS_BASE/module-08/section-8.1/audit-secrets-exposure.sh"

run_check "Vault architecture check" \
  "$SCRIPTS_BASE/module-08/section-8.1/vault-architecture-check.sh"

# ─── 10. KNOWN EXPLOITED VULNERABILITIES (BOD 22-01) ────────────────────
section "10. CISA KEV Exposure (SI-2 / BOD 22-01)"
run_check "KEV catalog cross-reference" \
  "$SCRIPTS_BASE/module-12/section-12.3/check-kev-exposure.sh"

# ─── CONSOLIDATED REPORT ─────────────────────────────────────────────────
log ""
log "${BLUE}╔══════════════════════════════════════════════════════════════╗${NC}"
log "${BLUE}║              FULL STIG ASSESSMENT SUMMARY                    ║${NC}"
log "${BLUE}╚══════════════════════════════════════════════════════════════╝${NC}"
log "Host:          $(hostname)"
log "Date:          $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Checks run:    $CHECKS_RUN"
log "Checks failed: $CHECKS_FAILED"
log ""
log "  CAT I   (Critical/High):  $CAT1_TOTAL finding group(s)"
log "  CAT II  (Medium):         $CAT2_TOTAL finding group(s)"
log "  CAT III (Low):            $CAT3_TOTAL finding group(s)"
log ""
log "Report: $REPORT"
log ""

if [ "$CAT1_TOTAL" -gt 0 ]; then
  log "${RED}STATUS: RED — CAT I findings present. System must not receive ATO.${NC}"
  log "All CAT I findings require immediate remediation."
elif [ "$CAT2_TOTAL" -gt 0 ]; then
  log "${YELLOW}STATUS: YELLOW — CAT II findings present.${NC}"
  log "Remediate before ATO or document risk acceptance with AO signature."
else
  log "${GREEN}STATUS: GREEN — No CAT I or CAT II findings.${NC}"
  log "System meets automated STIG check requirements."
fi

log ""
log "Note: Automated checks cover configuration state only. The following"
log "require manual verification per the STIG:"
log "  - Physical security controls"
log "  - Personnel security and training records"
log "  - Network topology documentation"
log "  - Incident response plan currency"
log "  - Supply chain provenance documentation"

# Exit code matches highest severity found
[ "$CAT1_TOTAL" -gt 0 ] && exit 2
[ "$CAT2_TOTAL" -gt 0 ] && exit 1
exit 0
