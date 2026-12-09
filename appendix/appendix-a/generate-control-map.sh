#!/usr/bin/env bash
set -euo pipefail

# Generates a live cross-reference between NIST SP 800-53 Rev 5 controls,
# C-block identifiers from the book, and the actual scripts present on disk.
# Verifies that every referenced script exists; flags missing ones.

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"; FAIL="${RED}[FAIL]${NC}"

SCRIPTS_BASE="${SCRIPTS_BASE:-$(dirname "$0")/../../..}"
OUTPUT_FORMAT="${1:-text}"   # text | csv | markdown | json
REPORT_DIR="${REPORT_DIR:-/var/log/compliance}"
mkdir -p "$REPORT_DIR"
TIMESTAMP=$(date +%Y%m%d%H%M%S)

# ─── Control mapping data ────────────────────────────────────────────────────
# Format: "NIST_CONTROL|C_BLOCK|SECTION|SCRIPT_RELATIVE_PATH|BASELINE"
CONTROLS=(
  "SC-7|C-1.1-1|1.1|module-01/section-1.1/check-isolation.sh|L,M,H"
  "SC-7(5)|C-1.1-2|1.1|module-01/section-1.1/check-vlan-vs-airgap.sh|M,H"
  "CA-3|C-1.2-1|1.2|module-01/section-1.2/check-network-isolation.sh|M,H"
  "SA-10|C-1.2-2|1.2|module-01/section-1.2/infrastructure-assessment.sh|M,H"
  "AU-8|C-1.3-3|1.3|module-01/section-1.3/check-ntp-sync.sh|L,M,H"
  "CM-6|C-1.3-4|1.3|module-01/section-1.3/check-ip-conflicts.sh|M,H"
  "CM-6|C-1.4-1|1.4|module-01/section-1.4/system-readiness-check.sh|L,M,H"
  "SI-7|C-1.4-2|1.4|module-01/section-1.4/verify-bundle.sh|M,H"
  "CM-8|C-1.4-3|1.4|module-01/section-1.4/save-environment-snapshot.sh|L,M,H"
  "CM-6|C-2.1-1|2.1|module-02/section-2.1/check-version-compatibility.sh|M,H"
  "SI-7|C-2.1-3|2.1|module-02/section-2.1/verify-bundle.sh|M,H"
  "CM-6|C-2.2-3|2.2|module-02/section-2.2/verify-installation.sh|L,M,H"
  "CM-6|C-2.3-1|2.3|module-02/section-2.3/check-daemon-config.sh|L,M,H"
  "CM-6|C-2.3-2|2.3|module-02/section-2.3/apply-daemon-config.sh|L,M,H"
  "CM-7|C-2.4-1|2.4|module-02/section-2.4/image-inventory.sh|M,H"
  "AC-2|C-3.3-1|3.3|module-03/section-3.3/audit-harbor-access.sh|M,H"
  "AC-2(3)|C-3.3-2|3.3|module-03/section-3.3/check-robot-account-activity.sh|H"
  "CM-6|C-3.3-3|3.3|module-03/section-3.3/configure-scanning-policy.sh|M,H"
  "RA-5|C-3.1-3|3.1|module-03/section-3.1/harbor-storage-report.sh|M,H"
  "CP-9|C-3.1-4|3.1|module-03/section-3.1/backup-all.sh|M,H"
  "SC-17|C-3.2-2|3.2|module-03/section-3.2/generate-harbor-certs.sh|M,H"
  "IA-2|C-3.5-1|3.5|module-03/section-3.5/configure-harbor-ldap.sh|L,M,H"
  "IA-2|C-3.5-2|3.5|module-03/section-3.5/test-harbor-ldap-login.sh|L,M,H"
  "AC-2|C-3.5-3|3.5|module-03/section-3.5/revoke-user-access.sh|M,H"
  "CA-7|C-5.1-1|5.1|module-05/section-5.1/security-audit.sh|M,H"
  "CM-8|C-5.1-2|5.1|module-05/section-5.1/audit-containers.sh|M,H"
  "AU-12|C-5.1-3|5.1|module-05/section-5.1/selinux-status-check.sh|M,H"
  "CM-6|C-5.2-1|5.2|module-05/section-5.2/check-container-hardening.sh|L,M,H"
  "CM-6|C-5.2-2|5.2|module-05/section-5.2/docker-bench-offline.sh|M,H"
  "SI-7|C-5.3-1|5.3|module-05/section-5.3/verify-signatures.sh|M,H"
  "SI-7|C-5.3-2|5.3|module-05/section-5.3/sign-image-cosign.sh|M,H"
  "RA-5|C-5.4-1|5.4|module-05/section-5.4/scan-image.sh|L,M,H"
  "RA-5(2)|C-5.4-2|5.4|module-05/section-5.4/update-trivy-db.sh|M,H"
  "IA-3|C-6.2-1|6.2|module-06/section-6.2/verify-svid.sh|M,H"
  "SC-8(1)|C-6.3-1|6.3|module-06/section-6.3/test-mtls-connection.sh|M,H"
  "SC-8(1)|C-6.3-2|6.3|module-06/section-6.3/mtls-coverage-report.sh|M,H"
  "SI-4|C-6.4-1|6.4|module-06/section-6.4/install-falco-offline.sh|M,H"
  "AU-12|C-6.4-2|6.4|module-06/section-6.4/configure-auditd-docker.sh|M,H"
  "SC-7|C-7.3-1|7.3|module-07/section-7.3/audit-network-connectivity.sh|L,M,H"
  "SC-17|C-7.4-1|7.4|module-07/section-7.4/create-internal-ca.sh|M,H"
  "SC-17|C-7.4-2|7.4|module-07/section-7.4/issue-service-cert.sh|M,H"
  "SC-17|C-7.4-3|7.4|module-07/section-7.4/check-cert-expiry.sh|M,H"
  "SC-28|C-8.1-1|8.1|module-08/section-8.1/audit-secrets-exposure.sh|M,H"
  "CA-7|C-8.1-2|8.1|module-08/section-8.1/vault-architecture-check.sh|M,H"
  "AU-9|C-8.2-1|8.2|module-08/section-8.2/init-vault-cluster.sh|M,H"
  "CP-9|C-8.2-2|8.2|module-08/section-8.2/vault-backup.sh|M,H"
  "SC-17|C-8.3-1|8.3|module-08/section-8.3/setup-pki-hierarchy.sh|M,H"
  "SC-17|C-8.3-2|8.3|module-08/section-8.3/issue-service-cert-vault.sh|M,H"
  "SC-17|C-8.3-4|8.3|module-08/section-8.3/check-crl-distribution.sh|H"
  "SC-28|C-8.4-1|8.4|module-08/section-8.4/setup-kv-structure.sh|M,H"
  "SC-28|C-8.4-2|8.4|module-08/section-8.4/rotate-static-secret.sh|M,H"
  "AU-12|C-8.4-4|8.4|module-08/section-8.4/audit-secret-access.sh|M,H"
  "IA-5|C-8.6-1|8.6|module-08/section-8.6/setup-approle.sh|M,H"
  "IA-5|C-8.6-2|8.6|module-08/section-8.6/generate-secret-id.sh|M,H"
  "IA-2|C-8.6-3|8.6|module-08/section-8.6/setup-ldap-auth.sh|M,H"
  "AU-2|C-10.1-1|10.1|module-10/section-10.1/deploy-monitoring-stack.sh|L,M,H"
  "AU-11|C-10.5-1|10.5|module-10/section-10.5/configure-log-retention.sh|M,H"
  "CP-9|C-11.1-1|11.1|module-11/section-11.1/backup-all.sh|L,M,H"
  "CP-9(1)|C-11.1-3|11.1|module-11/section-11.1/test-backup-restore.sh|M,H"
  "CP-4|C-11.5-1|11.5|module-11/section-11.5/dr-test.sh|M,H"
  "CP-10|C-11.5-2|11.5|module-11/section-11.5/full-restore-procedure.sh|M,H"
  "CA-7|C-12.1-1|12.1|module-12/section-12.1/conmon-report.sh|L,M,H"
  "CM-8|C-12.1-3|12.1|module-12/section-12.1/ssp-component-inventory.sh|L,M,H"
  "RA-5|C-12.1-4|12.1|module-12/section-12.1/check-trivy-db-age.sh|M,H"
  "CM-6|C-12.2-1|12.2|module-12/section-12.2/stig-check-docker.sh|M,H"
  "SI-2|C-12.3-1|12.3|module-12/section-12.3/check-kev-exposure.sh|L,M,H"
  "SC-7|C-12.3-2|12.3|module-12/section-12.3/verify-network-isolation.sh|M,H"
  "SC-8|C-12.4-1|12.4|module-12/section-12.4/tls-audit.sh|M,H"
  "SR-3|C-12.4-2|12.4|module-12/section-12.4/sbom-generate.sh|M,H"
)

# ─── Output generation ────────────────────────────────────────────────────────
MISSING=0; TOTAL=${#CONTROLS[@]}

generate_text() {
  printf "\n%-15s %-12s %-8s %-50s %-10s %-s\n" \
    "NIST_CTRL" "C_BLOCK" "SECT" "SCRIPT" "STATUS" "BASELINE"
  printf "%-15s %-12s %-8s %-50s %-10s %-s\n" \
    "---------" "-------" "----" "------" "------" "--------"

  for entry in "${CONTROLS[@]}"; do
    IFS='|' read -r nist cblock sect script_rel baseline <<< "$entry"
    SCRIPT_PATH="$SCRIPTS_BASE/$script_rel"
    if [ -f "$SCRIPT_PATH" ]; then
      STATUS="OK"
      COLOR="$PASS"
    else
      STATUS="MISSING"
      COLOR="$FAIL"
      ((MISSING++))
    fi
    printf "%-15s %-12s %-8s %-50s " "$nist" "$cblock" "$sect" "${script_rel##*/}"
    echo -e "$COLOR $baseline"
  done
}

generate_csv() {
  local outfile="$REPORT_DIR/control-map-${TIMESTAMP}.csv"
  echo "nist_control,c_block,section,script,script_exists,baseline" > "$outfile"
  for entry in "${CONTROLS[@]}"; do
    IFS='|' read -r nist cblock sect script_rel baseline <<< "$entry"
    SCRIPT_PATH="$SCRIPTS_BASE/$script_rel"
    EXISTS=$([ -f "$SCRIPT_PATH" ] && echo "yes" || echo "NO")
    [ "$EXISTS" = "NO" ] && ((MISSING++))
    echo "\"$nist\",\"$cblock\",\"$sect\",\"${script_rel##*/}\",\"$EXISTS\",\"$baseline\""
  done >> "$outfile"
  echo "CSV written: $outfile"
}

generate_markdown() {
  local outfile="$REPORT_DIR/control-map-${TIMESTAMP}.md"
  {
    echo "# NIST SP 800-53 → C-Block Control Map"
    echo "Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ) | Total controls: $TOTAL"
    echo ""
    echo "| NIST Control | C-Block | Section | Script | On Disk | Baseline |"
    echo "|---|---|---|---|---|---|"
    for entry in "${CONTROLS[@]}"; do
      IFS='|' read -r nist cblock sect script_rel baseline <<< "$entry"
      SCRIPT_PATH="$SCRIPTS_BASE/$script_rel"
      STATUS=$([ -f "$SCRIPT_PATH" ] && echo "✓" || { echo "MISSING"; ((MISSING++)); })
      echo "| \`$nist\` | $cblock | §$sect | \`${script_rel##*/}\` | $STATUS | $baseline |"
    done
  } > "$outfile"
  echo "Markdown written: $outfile"
}

generate_json() {
  local outfile="$REPORT_DIR/control-map-${TIMESTAMP}.json"
  python3 << PYEOF > "$outfile"
import json, os

controls = []
missing = 0

for entry in """
$(printf '%s\n' "${CONTROLS[@]}")
""".strip().split('\n'):
    parts = entry.split('|')
    if len(parts) != 5: continue
    nist, cblock, sect, script_rel, baseline = parts
    script_path = os.path.join('$SCRIPTS_BASE', script_rel)
    exists = os.path.isfile(script_path)
    if not exists: missing += 1
    controls.append({
        "nist_control": nist,
        "c_block": cblock,
        "section": sect,
        "script": script_rel.split('/')[-1],
        "script_path": script_rel,
        "on_disk": exists,
        "baseline": baseline
    })

result = {
    "generated_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
    "total_controls": len(controls),
    "missing_scripts": missing,
    "controls": controls
}
print(json.dumps(result, indent=2))
PYEOF
  echo "JSON written: $outfile"
}

# ─── Header ───────────────────────────────────────────────────────────────────
echo "=== NIST SP 800-53 → C-Block Control Mapping ==="
echo "Scripts base: $SCRIPTS_BASE"
echo "Format: $OUTPUT_FORMAT | Total controls: $TOTAL"
echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

case "$OUTPUT_FORMAT" in
  csv)      generate_csv ;;
  markdown) generate_markdown ;;
  json)     generate_json ;;
  *)        generate_text ;;
esac

echo ""
echo "=== Summary ==="
echo "Total controls mapped: $TOTAL"
if [ "$MISSING" -gt 0 ]; then
  echo -e "$FAIL Missing scripts on disk: $MISSING"
  echo "     Check SCRIPTS_BASE=$SCRIPTS_BASE"
  exit 1
else
  echo -e "$PASS All $TOTAL referenced scripts are present on disk"
fi
