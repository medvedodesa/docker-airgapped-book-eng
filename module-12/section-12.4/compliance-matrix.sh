#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; BLUE='\033[0;34m'; NC='\033[0m'

OUTPUT_FORMAT="${1:-text}"  # text, csv, json
REPORT_DIR="${REPORT_DIR:-/var/log/compliance}"
mkdir -p "$REPORT_DIR"
REPORT="$REPORT_DIR/compliance-matrix-$(date +%Y%m%d)"

echo -e "${GREEN}=== Cross-Framework Compliance Matrix ===${NC}"
echo "Reference: C-block controls → NIST 800-53 / CMMC / NIS2 / ENISA"
echo ""

# Generate matrix via Python for clean tabular/CSV/JSON output
python3 << 'PYEOF'
import json, sys, os

# Complete cross-framework mapping
# Format: (C-control, description, NIST_800-53, NIST_800-171, CMMC_L2, NIS2_Art21, ENISA_measure, script)
MATRIX = [
    # Module 1 — Network Isolation
    ("C-1.1-1", "Physical network isolation",
     "SC-7, SC-7(5)", "3.13.1", "SC.1.175", "a", "Network security", "check-isolation.sh"),
    ("C-1.1-2", "Air gap vs VLAN distinction",
     "SC-7, SC-7(18)", "3.13.5", "SC.3.183", "a", "Network segmentation", "check-vlan-vs-airgap.sh"),
    ("C-1.3-3", "NTP time synchronization",
     "AU-8, AU-8(1)", "3.3.7", "AU.3.045", "b", "Integrity controls", "check-ntp-sync.sh"),
    ("C-1.4-1", "System readiness verification",
     "CM-6, CM-7", "3.4.2", "CM.2.062", "b", "Security configuration", "system-readiness-check.sh"),
    ("C-1.4-2", "Bundle integrity verification",
     "SI-7, SI-7(6)", "3.13.10", "SI.3.218", "b", "Integrity monitoring", "verify-bundle.sh"),

    # Module 2 — Docker Installation
    ("C-2.1-1", "OS version compatibility",
     "CM-6, CM-7(1)", "3.4.1", "CM.2.061", "b", "Vulnerability management", "check-version-compatibility.sh"),
    ("C-2.2-3", "Post-install verification",
     "CM-6, SA-10", "3.4.6", "CM.2.062", "b", "Security configuration", "verify-installation.sh"),
    ("C-2.3-1", "Daemon configuration hardening",
     "CM-6, CM-7", "3.4.2", "CM.2.062", "b", "Hardening", "check-daemon-config.sh"),

    # Module 3 — Harbor
    ("C-3.1-1", "Harbor health monitoring",
     "SI-2, CA-7", "3.11.1", "SI.1.210", "b", "Monitoring", "harbor-health-check.sh"),
    ("C-3.3-1", "Access control least privilege",
     "AC-2, AC-6", "3.1.1", "AC.1.001", "a", "Access control", "audit-harbor-access.sh"),
    ("C-3.3-2", "Robot account expiration",
     "AC-2(3), IA-5(1)", "3.5.3", "IA.3.083", "a", "Identity management", "check-robot-account-activity.sh"),
    ("C-3.5-1", "LDAP authentication",
     "IA-2, IA-8", "3.5.1", "IA.1.076", "a", "Authentication", "configure-harbor-ldap.sh"),

    # Module 4 — Security
    ("C-4.1-1", "Host security audit",
     "CA-7, SI-7", "3.11.1", "RA.2.141", "b", "Security monitoring", "security-audit.sh"),
    ("C-4.2-1", "Container hardening",
     "CM-6, CM-7", "3.4.2", "CM.2.062", "b", "Hardening", "check-container-hardening.sh"),
    ("C-4.3-1", "Image signing with Cosign",
     "SI-7, SI-7(6)", "3.13.10", "SI.3.218", "b", "Integrity", "verify-signatures.sh"),
    ("C-4.4-1", "Vulnerability scanning",
     "RA-5, SI-2", "3.11.2", "RA.2.142", "b", "Vulnerability management", "scan-image.sh"),
    ("C-4.4-2", "Trivy DB freshness",
     "RA-5, SI-2(2)", "3.11.2", "RA.2.142", "b", "Vulnerability management", "check-trivy-db-age.sh"),

    # Module 5 — Zero Trust
    ("C-5.1-1", "Zero trust maturity assessment",
     "AC-17, SC-7", "3.1.3", "AC.2.007", "a", "Zero trust architecture", "zero-trust-assessment.sh"),
    ("C-5.2-1", "SPIRE/SVID workload identity",
     "IA-3, SC-17", "3.5.2", "IA.1.077", "a", "Identity", "verify-svid.sh"),
    ("C-5.3-1", "mTLS enforcement",
     "SC-8, SC-8(1)", "3.13.8", "SC.3.177", "b", "Cryptography", "test-mtls-connection.sh"),
    ("C-5.4-1", "Falco behavioral detection",
     "SI-4, AU-12", "3.3.1", "SI.2.214", "b", "Intrusion detection", "install-falco-offline.sh"),

    # Module 6 — Networking
    ("C-6.3-1", "Network connectivity audit",
     "SC-7, CA-3", "3.13.1", "SC.1.175", "a", "Network security", "audit-network-connectivity.sh"),
    ("C-6.4-1", "Internal PKI CA",
     "SC-17, IA-5(2)", "3.13.10", "SC.3.185", "b", "Cryptography", "create-internal-ca.sh"),

    # Module 7 — Vault
    ("C-7.1-1", "Secrets exposure audit",
     "SC-28, SI-12", "3.13.16", "SC.3.187", "b", "Data protection", "audit-secrets-exposure.sh"),
    ("C-7.2-1", "Vault initialization",
     "AC-17, AU-9", "3.3.8", "AU.3.046", "b", "Access control", "init-vault-cluster.sh"),
    ("C-7.3-1", "PKI hierarchy in Vault",
     "SC-17, SC-8", "3.13.10", "SC.3.185", "b", "Cryptography", "setup-pki-hierarchy.sh"),
    ("C-7.6-1", "AppRole authentication",
     "IA-2, IA-5", "3.5.3", "IA.3.083", "a", "Authentication", "setup-approle.sh"),

    # Module 9 — Images
    ("C-9.1-1", "Base image inventory",
     "CM-8, SA-14", "3.4.1", "CM.2.063", "b", "Asset management", "inventory-base-images.sh"),
    ("C-9.4-1", "Distroless image transfer",
     "CM-6, SI-7", "3.4.2", "SI.3.218", "b", "Supply chain", "transfer-distroless-images.sh"),

    # Module 10 — Monitoring
    ("C-10.1-1", "Monitoring stack deployment",
     "AU-2, CA-7", "3.3.1", "AU.2.041", "b", "Monitoring", "deploy-monitoring-stack.sh"),
    ("C-10.5-1", "Log retention policy",
     "AU-11, AU-12", "3.3.2", "AU.2.042", "b", "Audit logging", "configure-log-retention.sh"),

    # Module 11 — Operations
    ("C-11.1-1", "Unified backup",
     "CP-9, CP-9(1)", "3.8.9", "MP.1.118", "b", "Backup", "backup-all.sh"),
    ("C-11.5-1", "DR test procedure",
     "CP-4, IR-3", "3.6.1", "IR.2.092", "b", "Recovery", "dr-test.sh"),

    # Module 12 — Compliance
    ("C-12.1-1", "Continuous monitoring report",
     "CA-7, PL-2", "3.12.3", "CA.3.161", "b", "Risk management", "conmon-report.sh"),
    ("C-12.2-1", "Docker STIG check",
     "CM-6, RA-5", "3.4.2", "RA.2.141", "b", "Hardening", "stig-check-docker.sh"),
    ("C-12.3-1", "KEV exposure check",
     "SI-2, RA-5", "3.11.3", "RA.2.142", "b", "Vulnerability management", "check-kev-exposure.sh"),
    ("C-12.4-1", "TLS audit",
     "SC-8, SC-17", "3.13.8", "SC.3.177", "b", "Cryptography", "tls-audit.sh"),
    ("C-12.4-2", "SBOM generation",
     "SA-8, SR-3", "3.14.7", "CM.4.169", "b", "Supply chain", "sbom-generate.sh"),
]

output_format = os.environ.get('OUTPUT_FORMAT', 'text')
report_base = os.environ.get('REPORT_DIR', '/var/log/compliance') + '/compliance-matrix-' + \
    __import__('datetime').date.today().strftime('%Y%m%d')

if output_format == 'csv':
    outfile = report_base + '.csv'
    with open(outfile, 'w') as f:
        f.write("C_control,description,NIST_800-53,NIST_800-171,CMMC_Level2,NIS2_Art21,ENISA,script\n")
        for row in MATRIX:
            f.write(','.join(f'"{x}"' for x in row) + '\n')
    print(f"CSV written: {outfile}")

elif output_format == 'json':
    outfile = report_base + '.json'
    data = []
    for row in MATRIX:
        data.append({
            "control": row[0], "description": row[1],
            "nist_800_53": row[2], "nist_800_171": row[3],
            "cmmc_l2": row[4], "nis2_art21": row[5],
            "enisa": row[6], "script": row[7]
        })
    with open(outfile, 'w') as f:
        json.dump({"controls": data, "total": len(data)}, f, indent=2)
    print(f"JSON written: {outfile}")

else:
    print(f"{'CONTROL':<12} {'NIST 800-53':<20} {'CMMC':<12} {'NIS2':<6} {'SCRIPT'}")
    print(f"{'-------':<12} {'-----------':<20} {'----':<12} {'----':<6} {'------'}")
    for row in MATRIX:
        print(f"{row[0]:<12} {row[2]:<20} {row[4]:<12} {row[5]:<6} {row[7]}")

    print(f"\nTotal controls mapped: {len(MATRIX)}")

    outfile = report_base + '.txt'
    with open(outfile, 'w') as f:
        f.write(f"Cross-Framework Compliance Matrix — {__import__('datetime').date.today()}\n\n")
        f.write(f"{'CONTROL':<12} {'DESCRIPTION':<45} {'NIST 800-53':<20} {'CMMC L2':<12} {'NIS2':<6} {'SCRIPT'}\n")
        for row in MATRIX:
            f.write(f"{row[0]:<12} {row[1][:45]:<45} {row[2]:<20} {row[4]:<12} {row[5]:<6} {row[7]}\n")
    print(f"\nReport: {outfile}")
PYEOF

echo ""
echo -e "${GREEN}Usage:${NC}"
echo "  $0 text   — formatted text table (default)"
echo "  $0 csv    — CSV for spreadsheet/GRC tool import"
echo "  $0 json   — JSON for automated compliance tooling"
