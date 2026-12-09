#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

EVIDENCE_BASE="${EVIDENCE_BASE:-/var/lib/cmmc-evidence}"
STALE_DAYS="${STALE_DAYS:-90}"
REPORT="cmmc-evidence-check-$(date +%Y%m%d).txt"
GAPS=0; STALE=0

log() { echo -e "$1" | tee -a "$REPORT"; }

{
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║       CMMC Level 2 Evidence Artifact Check                   ║"
  echo "║       Reference: NIST SP 800-171 / CMMC Level 2             ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
  echo "Date:           $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Evidence base:  $EVIDENCE_BASE"
  echo "Stale threshold: ${STALE_DAYS} days"
} | tee "$REPORT"
log ""

NOW_EPOCH=$(date +%s)

check_evidence() {
  local domain="$1"
  local control="$2"
  local description="$3"
  local expected_file="${4:-}"
  local expected_script="${5:-}"

  # Check if evidence file exists
  FOUND=false
  FOUND_FILE=""

  if [ -n "$expected_file" ]; then
    # Look for the evidence file in the evidence base
    FOUND_FILES=$(find "$EVIDENCE_BASE" -name "$expected_file" 2>/dev/null | head -1 || true)
    if [ -n "$FOUND_FILES" ]; then
      FOUND=true
      FOUND_FILE="$FOUND_FILES"
    fi
  fi

  # Also check common log/report locations
  if [ "$FOUND" = "false" ] && [ -n "$expected_script" ]; then
    FOUND_FILES=$(find /var/log -name "*$(echo "$expected_script" | tr -d '.sh')*" 2>/dev/null | \
      sort -r | head -1 || true)
    [ -n "$FOUND_FILES" ] && { FOUND=true; FOUND_FILE="$FOUND_FILES"; }
  fi

  if [ "$FOUND" = "true" ] && [ -n "$FOUND_FILE" ]; then
    FILE_AGE=$(( ( NOW_EPOCH - $(stat -c %Y "$FOUND_FILE" 2>/dev/null || echo "0") ) / 86400 ))
    if [ "$FILE_AGE" -le "$STALE_DAYS" ]; then
      log "$PASS [$control] $description (${FILE_AGE}d old)"
    else
      log "$WARN [$control] $description — artifact is ${FILE_AGE}d old (stale >$STALE_DAYS d)"
      ((STALE++))
    fi
  else
    log "$FAIL [$control] $description — NO EVIDENCE FOUND"
    log "        Expected: ${expected_file:-${expected_script:-unspecified}}"
    ((GAPS++))
  fi
}

# CMMC Domain: AC — Access Control (17 practices)
log "═══ Domain: AC — Access Control ==="
check_evidence "AC" "AC.1.001" "Limit system access to authorized users" \
  "harbor-access-audit-*.csv" "audit-harbor-access.sh"
check_evidence "AC" "AC.1.002" "Limit access to authorized transactions" \
  "vault-secret-access-*.csv" "audit-secret-access.sh"
check_evidence "AC" "AC.2.006" "Use non-privileged accounts for non-security functions" \
  "stig-docker-*.txt" "stig-check-docker.sh"
check_evidence "AC" "AC.2.007" "Prevent non-privileged users from executing privileged functions" \
  "security-audit-*.txt" "security-audit.sh"

# CMMC Domain: AU — Audit and Accountability (9 practices)
log ""
log "═══ Domain: AU — Audit and Accountability ==="
check_evidence "AU" "AU.2.041" "Create and retain audit records" \
  "vault/audit.log" ""
check_evidence "AU" "AU.2.042" "Ensure audit record can trace events to individuals" \
  "pipeline-access-audit-*.csv" "audit-pipeline-access.sh"
check_evidence "AU" "AU.3.045" "Review and update logged events" \
  "morning-check-*.txt" "morning-check.sh"
check_evidence "AU" "AU.3.046" "Alert in the event of audit process failure" \
  "harbor-metrics-setup.sh" ""

# CMMC Domain: CM — Configuration Management (9 practices)
log ""
log "═══ Domain: CM — Configuration Management ==="
check_evidence "CM" "CM.2.061" "Establish baselines for organizational systems" \
  "snapshot-*.txt" "save-environment-snapshot.sh"
check_evidence "CM" "CM.2.062" "Establish configuration settings" \
  "check-daemon-config-*.txt" "check-daemon-config.sh"
check_evidence "CM" "CM.2.063" "Track, review, and log changes" \
  "ssp-inventory-*.txt" "ssp-component-inventory.sh"
check_evidence "CM" "CM.3.068" "Restrict, disable, and prevent use of nonessential programs" \
  "check-container-hardening-*.txt" "check-container-hardening.sh"

# CMMC Domain: IA — Identification and Authentication (11 practices)
log ""
log "═══ Domain: IA — Identification and Authentication ==="
check_evidence "IA" "IA.1.076" "Identify and authenticate organizational users" \
  "ldap-integration-test-*.txt" "test-harbor-ldap-login.sh"
check_evidence "IA" "IA.1.077" "Authenticate users before granting access" \
  "harbor-access-audit-*.csv" ""
check_evidence "IA" "IA.3.083" "Employ replay-resistant authentication mechanisms" \
  "check-cert-expiry-*.txt" "check-cert-expiry.sh"

# CMMC Domain: IR — Incident Response (3 practices)
log ""
log "═══ Domain: IR — Incident Response ==="
check_evidence "IR" "IR.2.092" "Establish operational incident-handling capability" \
  "dr-test-*.txt" "dr-test.sh"
check_evidence "IR" "IR.2.093" "Track, document, and report incidents" \
  "falco-handler.log" "falco-alert-handler.sh"

# CMMC Domain: MA — Maintenance (6 practices)
log ""
log "═══ Domain: MA — Maintenance ==="
check_evidence "MA" "MA.2.111" "Perform maintenance on systems" \
  "package-update-history.log" "update-system-packages.sh"
check_evidence "MA" "MA.2.113" "Control maintenance tools" \
  "conmon-report-*.txt" ""

# CMMC Domain: MP — Media Protection (9 practices)
log ""
log "═══ Domain: MP — Media Protection ==="
check_evidence "MP" "MP.1.118" "Protect system media containing CUI" \
  "verify-bundle-*.txt" "verify-bundle.sh"
check_evidence "MP" "MP.2.120" "Control access to media containing CUI" \
  "prepare-transfer-bundle-*.txt" ""

# CMMC Domain: RA — Risk Assessment (3 practices)
log ""
log "═══ Domain: RA — Risk Assessment ==="
check_evidence "RA" "RA.2.141" "Periodically assess risk" \
  "stig-docker-*.txt" "stig-check-docker.sh"
check_evidence "RA" "RA.2.142" "Scan for vulnerabilities" \
  "scan-report-*.txt" "scan-image.sh"
check_evidence "RA" "RA.3.147" "Periodically perform risk assessments" \
  "zero-trust-assessment-*.json" "zero-trust-assessment.sh"

# CMMC Domain: SC — System and Communications Protection (16 practices)
log ""
log "═══ Domain: SC — System and Communications Protection ==="
check_evidence "SC" "SC.1.175" "Implement subnetworks for publicly accessible system components" \
  "network-audit-*.txt" "network-audit.sh"
check_evidence "SC" "SC.1.176" "Deny communications by default" \
  "audit-network-connectivity-*.csv" ""
check_evidence "SC" "SC.3.177" "Employ FIPS-validated cryptography" \
  "system-readiness-check-*.txt" "system-readiness-check.sh"
check_evidence "SC" "SC.3.185" "Implement cryptographic mechanisms" \
  "mtls-coverage-*.csv" "mtls-coverage-report.sh"

# CMMC Domain: SI — System and Information Integrity (7 practices)
log ""
log "═══ Domain: SI — System and Information Integrity ==="
check_evidence "SI" "SI.1.210" "Identify, report, and correct system flaws" \
  "package-update-history.log" ""
check_evidence "SI" "SI.1.211" "Provide protection from malicious code" \
  "check-container-hardening-*.txt" ""
check_evidence "SI" "SI.2.214" "Monitor alerts and advisories" \
  "morning-check-*.txt" "morning-check.sh"
check_evidence "SI" "SI.2.216" "Monitor and manage connections to external systems" \
  "isolation-report-*.txt" "check-isolation.sh"

log ""
log "══════════════════════════════════════════════════════════════"
log "CMMC Level 2 Evidence Check Summary"
log "══════════════════════════════════════════════════════════════"
log "Evidence gaps (no artifact found): $GAPS"
log "Stale artifacts (>${STALE_DAYS}d old): $STALE"
log ""
TOTAL_CONTROLS=$(grep -c "check_evidence" "$0" 2>/dev/null || echo "?")
COVERED=$(( TOTAL_CONTROLS - GAPS ))
log "Coverage: $COVERED / $TOTAL_CONTROLS controls have evidence"
log ""
[ "$GAPS" -gt 0 ] && log "${RED}ACTION REQUIRED:${NC} Create evidence artifacts for $GAPS gap(s) before assessment"
[ "$STALE" -gt 0 ] && log "${YELLOW}ACTION REQUIRED:${NC} Refresh $STALE stale artifact(s)"
log ""
log "Report: $REPORT"
log "Store in: $EVIDENCE_BASE (retain 3 years per DFARS 252.204-7012)"

[ "$GAPS" -gt 0 ] && exit 1 || exit 0
