#!/usr/bin/env bash
set -euo pipefail

# Auto-generates the companion scripts catalog (Appendix C) from the actual
# scripts directory on disk. Verifies script presence, checks execute bit,
# validates shebang and set -euo pipefail, counts by module.
# Output formats: text (default), markdown, csv, json.

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"; FAIL="${RED}[FAIL]${NC}"

SCRIPTS_BASE="${SCRIPTS_BASE:-$(dirname "$0")/../..}"
OUTPUT_FORMAT="${1:-text}"   # text | markdown | csv | json | verify
REPORT_DIR="${REPORT_DIR:-/var/log/compliance}"
mkdir -p "$REPORT_DIR"
TIMESTAMP=$(date +%Y%m%d)

TOTAL=0; MISSING_SHEBANG=0; MISSING_STRICT=0; NOT_EXECUTABLE=0

# ─── Script inventory with inline descriptions ───────────────────────────────
# Format: module_dir|section_dir|script_name|description
SCRIPTS=(
  # Module 1
  "module-01|section-1.1|check-isolation.sh|Verifies absence of routes to external networks and active external connections"
  "module-01|section-1.1|check-vlan-vs-airgap.sh|Analyzes host network configuration for VLAN vs physical air gap indicators"
  "module-01|section-1.2|check-network-isolation.sh|Verifies host isolation: routes, DNS, TCP connectivity, ICMP, firewall rules"
  "module-01|section-1.2|infrastructure-assessment.sh|Evaluates infrastructure readiness: RAM, CPU, disk, OS, NTP, ports"
  "module-01|section-1.2|prepare-initial-bundle.sh|Prepares and validates the initial transfer package with SHA256SUMS"
  "module-01|section-1.3|storage-calculator.sh|Interactive storage capacity calculator for all enclave components"
  "module-01|section-1.3|check-ip-conflicts.sh|Checks Docker IP ranges against host routes for conflicts"
  "module-01|section-1.3|check-ntp-sync.sh|Verifies time synchronization; checks ≤1s skew criterion"
  "module-01|section-1.4|system-readiness-check.sh|Checks kernel, filesystem, modules, sysctl, FIPS before Docker install"
  "module-01|section-1.4|prepare-transfer-bundle.sh|Assembles transfer bundle with manifest and checksums"
  "module-01|section-1.4|verify-bundle.sh|Verifies bundle SHA-256 integrity; exit 0 only if all pass"
  "module-01|section-1.4|save-environment-snapshot.sh|Records all component versions as CM-6 configuration baseline"
  # Module 2
  "module-02|section-2.1|download-docker-offline.sh|Downloads Docker CE packages with full dependency tree and SHA-256"
  "module-02|section-2.1|verify-bundle.sh|Verifies transfer bundle integrity (shared)"
  "module-02|section-2.1|check-version-compatibility.sh|Checks docker-ce/containerd.io version compatibility"
  "module-02|section-2.2|install-docker-deb.sh|Docker installation on Ubuntu/Debian in correct order"
  "module-02|section-2.2|install-docker-rpm.sh|Docker installation on RHEL; fixes post-STIG ip_forward"
  "module-02|section-2.2|install-docker-binary.sh|Installs Docker from binary archive with systemd units"
  "module-02|section-2.2|verify-installation.sh|Post-install verification: versions, storage driver, SELinux, test container"
  "module-02|section-2.3|check-daemon-config.sh|Audits daemon.json: log driver, storage, insecure-registries, live-restore"
  "module-02|section-2.3|apply-daemon-config.sh|Applies daemon.json with validation and graceful restart"
  "module-02|section-2.4|export-images.sh|Exports image set into dated archive with checksums"
  "module-02|section-2.4|import-images.sh|Imports with SHA-256 verification and Harbor push"
  "module-02|section-2.4|sync-images-skopeo.sh|Skopeo sync in 4 modes: export, import, copy, inspect"
  "module-02|section-2.4|image-inventory.sh|Inventories all Harbor images via API; flags :latest tags"
  "module-02|section-2.5|update-docker-rolling.sh|Sequential Docker update across hosts via SSH with health checks"
  # Module 3
  "module-03|section-3.1|harbor-requirements-check.sh|Checks Harbor hardware and software requirements"
  "module-03|section-3.1|harbor-health-check.sh|Verifies all Harbor component status via /api/v2.0/health"
  "module-03|section-3.1|harbor-metrics-setup.sh|Configures Harbor metrics scraping in Prometheus"
  "module-03|section-3.1|harbor-storage-report.sh|Reports blob storage utilization with thresholds"
  "module-03|section-3.1|backup-all.sh|PostgreSQL + blob storage backup with checksums"
  "module-03|section-3.2|download-harbor-offline.sh|Downloads Harbor offline installer with GPG and SHA-256 verification"
  "module-03|section-3.2|generate-harbor-certs.sh|Creates temporary self-signed TLS certificate for initial deployment"
  "module-03|section-3.2|install-harbor.sh|Installs Harbor with prerequisite checks and health wait"
  "module-03|section-3.2|configure-docker-for-harbor.sh|Configures Docker hosts to trust Harbor CA"
  "module-03|section-3.2|verify-harbor-install.sh|Three-level Harbor verification: containers, API, pull test"
  "module-03|section-3.2|configure-harbor-ha.sh|Configures two Harbor instances in active-standby"
  "module-03|section-3.3|setup-harbor-projects.sh|Creates project structure and baseline policies via Harbor API"
  "module-03|section-3.3|create-robot-account.sh|Creates Robot Account with 90-day expiration; stores token in Vault"
  "module-03|section-3.3|check-robot-account-activity.sh|Reports Robot Account expiration and TTL policy compliance"
  "module-03|section-3.3|audit-harbor-access.sh|Reports access rights across all projects; flags excessive privileges"
  "module-03|section-3.3|configure-scanning-policy.sh|Sets Trivy scanner and Critical CVE block policy per project"
  "module-03|section-3.4|setup-replication.sh|Creates replication endpoint and policy via Harbor API"
  "module-03|section-3.4|check-replication-status.sh|Monitors replication job status; flags failed and stalled jobs"
  "module-03|section-3.4|replication-audit-report.sh|Generates replication history CSV report"
  "module-03|section-3.5|configure-harbor-ldap.sh|Configures LDAP authentication via Harbor API"
  "module-03|section-3.5|sync-ldap-groups.sh|Triggers LDAP group import and verifies role mappings"
  "module-03|section-3.5|test-harbor-ldap-login.sh|Tests LDAP user login; generates C-3.5-1 artifact"
  "module-03|section-3.5|revoke-user-access.sh|Immediately revokes all access for a user; supports --dry-run"
  # Module 4
  "module-05|section-5.1|security-audit.sh|Host and Docker daemon security audit"
  "module-05|section-5.1|audit-containers.sh|Per-container audit: capabilities, seccomp, user, mounts"
  "module-05|section-5.1|selinux-status-check.sh|Checks SELinux/AppArmor enforcing status"
  "module-05|section-5.1|save-environment-snapshot.sh|Captures security configuration state snapshot"
  "module-05|section-5.2|check-container-hardening.sh|Checks privileged, caps, seccomp, no-new-privs, mounts"
  "module-05|section-5.2|lint-dockerfile.sh|Runs Hadolint with corporate rule file"
  "module-05|section-5.2|docker-bench-offline.sh|Runs Docker Bench for Security from local Harbor image"
  "module-05|section-5.3|setup-cosign-vault.sh|Configures Cosign with Vault Transit key"
  "module-05|section-5.3|verify-signatures.sh|Verifies image signature before deployment"
  "module-05|section-5.3|sign-image-cosign.sh|Signs image via Cosign with Vault Transit in CI/CD"
  "module-05|section-5.4|scan-image.sh|Trivy scan; exit 1 on Critical, exit 2 on High CVEs"
  "module-05|section-5.4|update-trivy-db.sh|Downloads (Zone 0) or installs (air-gapped) Trivy DB"
  "module-05|section-5.4|setup-trivy-pipeline.sh|Generates GitLab CI Trivy job template"
  # Module 5
  "module-06|section-6.1|zero-trust-assessment.sh|ZT maturity assessment across 5 domains (1-5 scale)"
  "module-06|section-6.1|zero-trust-maturity-report.sh|Structured ZT gap analysis vs CISA ZT Maturity Model v2.0"
  "module-06|section-6.2|install-spire-offline.sh|Installs SPIRE Server and Agent from local binaries"
  "module-06|section-6.2|register-workload.sh|Registers workload in SPIRE with Docker selectors"
  "module-06|section-6.2|verify-svid.sh|Verifies SVID content and TTL"
  "module-06|section-6.3|test-mtls-connection.sh|Tests mTLS: success with cert, rejection without"
  "module-06|section-6.3|diagnose-mtls.sh|Five-step mTLS diagnostics: TLS, chain, expiry, CN, pg_hba"
  "module-06|section-6.3|mtls-coverage-report.sh|mTLS coverage report and certificate expiry check"
  "module-06|section-6.4|install-falco-offline.sh|Installs Falco with kernel module or eBPF probe"
  "module-06|section-6.4|configure-auditd-docker.sh|Configures auditd rules for Docker infrastructure"
  "module-06|section-6.4|falco-alert-handler.sh|Forwards Falco alerts to Alertmanager and Loki"
  "module-06|section-6.5|verify-zero-trust.sh|Four-level ZT verification: SVID, mTLS, Falco, auditd"
  # Module 6
  "module-07|section-7.1|inspect-networks.sh|Inventories Docker networks with subnets and attached containers"
  "module-07|section-7.1|create-internal-network.sh|Creates isolated internal Docker bridge network"
  "module-07|section-7.1|test-network-isolation.sh|Verifies connectivity matrix between containers"
  "module-07|section-7.2|check-dns-config.sh|DNS diagnostics: resolv.conf, daemon.json, external blocking"
  "module-07|section-7.2|install-coredns.sh|Installs CoreDNS from local archive for .internal zone"
  "module-07|section-7.3|audit-network-connectivity.sh|Tests full container connectivity matrix"
  "module-07|section-7.3|save-iptables-rules.sh|Persists iptables rules via systemd"
  "module-07|section-7.4|create-internal-ca.sh|Generates root CA and intermediate CA"
  "module-07|section-7.4|issue-service-cert.sh|Issues service certificate with specified SANs"
  "module-07|section-7.4|check-cert-expiry.sh|Checks certificate validity; 30d warn, 7d fail"
  "module-07|section-7.5|network-audit.sh|Full Docker network audit with baseline comparison"
  "module-07|section-7.5|show-container-connections.sh|Shows container connections via nsenter"
  "module-07|section-7.5|watch-docker-events.sh|Collects Docker events to log and systemd journal"
  # Module 7
  "module-08|section-8.1|audit-secrets-exposure.sh|Checks env vars, compose files, layers for secrets"
  "module-08|section-8.1|vault-architecture-check.sh|Checks Vault state, engines, auth methods, audit log"
  "module-08|section-8.2|install-vault-offline.sh|Installs Vault from local binary with mlock capability"
  "module-08|section-8.2|setup-vault-systemd.sh|Creates secure systemd unit for Vault"
  "module-08|section-8.2|init-vault-cluster.sh|Initializes Vault, generates keys, enables audit log"
  "module-08|section-8.2|vault-backup.sh|Creates Raft snapshot with verification and rotation"
  "module-08|section-8.3|setup-pki-hierarchy.sh|Two-level PKI in Vault: root CA, intermediate CA, roles"
  "module-08|section-8.3|issue-service-cert-vault.sh|Issues service cert from Vault PKI"
  "module-08|section-8.3|setup-vault-agent-tls.sh|Configures Vault Agent sidecar for cert auto-renewal"
  "module-08|section-8.3|check-crl-distribution.sh|Verifies CRL endpoint accessibility for all PKI mounts"
  "module-08|section-8.4|setup-kv-structure.sh|Creates KV v2 path structure and team policies"
  "module-08|section-8.4|rotate-static-secret.sh|Rotates static secret with consumer verification"
  "module-08|section-8.4|vault-agent-sidecar.sh|Generates Vault Agent Docker Compose sidecar template"
  "module-08|section-8.4|audit-secret-access.sh|Analyzes Vault audit log for access patterns"
  "module-08|section-8.5|setup-database-engine.sh|Configures Database engine for PostgreSQL dynamic creds"
  "module-08|section-8.5|setup-ssh-engine.sh|Configures Vault SSH CA for signed certificates"
  "module-08|section-8.5|revoke-lease.sh|Force-revokes a Vault lease or all leases under a prefix"
  "module-08|section-8.5|list-active-leases.sh|Lists active leases with expiration times"
  "module-08|section-8.6|setup-approle.sh|Creates AppRole with TTL, usage count, CIDR constraints"
  "module-08|section-8.6|generate-secret-id.sh|Generates Secret ID with audit log entry"
  "module-08|section-8.6|setup-ldap-auth.sh|Configures Vault LDAP auth with group-to-policy mapping"
  "module-08|section-8.6|generate-root-token.sh|Emergency root token with two-person integrity"
  # Module 8
  "module-09|section-9.1|install-gitlab-offline.sh|Installs GitLab CE from local package"
  "module-09|section-9.1|configure-gitlab-airgap.sh|Disables all GitLab external connections"
  "module-09|section-9.1|register-gitlab-runner.sh|Registers Docker runner with Harbor-only images"
  "module-09|section-9.1|gitlab-backup.sh|GitLab backup: application archive + secrets.json"
  "module-09|section-9.2|install-jenkins-offline.sh|Installs Jenkins with pre-loaded plugins"
  "module-09|section-9.2|install-concourse-offline.sh|Deploys Concourse CI via Docker Compose"
  "module-09|section-9.2|configure-tekton-offline.sh|Configures Tekton with Harbor-sourced images"
  "module-09|section-9.3|configure-runner-security.sh|Hardens GitLab Runner: Harbor-only, no privileged"
  "module-09|section-9.3|setup-trivy-pipeline.sh|Integrates Trivy into GitLab CI pipeline"
  "module-09|section-9.3|audit-pipeline-access.sh|Analyzes GitLab audit log for security events"
  "module-09|section-9.4|setup-vault-approle-ci.sh|Configures Vault AppRole for CI/CD (15min TTL)"
  "module-09|section-9.4|sign-image-cosign.sh|Signs images in CI/CD via Vault Transit"
  "module-09|section-9.4|setup-nexus-mirrors.sh|Configures Nexus Maven, npm, PyPI proxy repos"
  "module-09|section-9.5|install-nexus-offline.sh|Installs Nexus Repository OSS from local archive"
  "module-09|section-9.5|setup-harbor-retention.sh|Configures Harbor image retention policies"
  "module-09|section-9.5|configure-build-cache.sh|Configures Maven, npm, pip to use Nexus"
  "module-09|section-9.6|rolling-update.sh|Sequential service update with rollback on failure"
  "module-09|section-9.6|blue-green-deploy.sh|Blue-green deployment via Nginx upstream switching"
  "module-09|section-9.6|deploy-with-vault.sh|Deployment with Vault AppRole secret injection"
  # Module 9
  "module-04|section-4.1|inventory-base-images.sh|Inventories FROM statements; checks Harbor presence"
  "module-04|section-4.1|transfer-base-image.sh|Bundle or load base image with Trivy scan gate"
  "module-04|section-4.1|update-base-image.sh|Updates base image, triggers rebuild pipelines"
  "module-04|section-4.2|lint-dockerfile.sh|Hadolint with corporate rules"
  "module-04|section-4.2|build-with-secrets.sh|BuildKit secret mount pattern demonstration"
  "module-04|section-4.3|compare-image-sizes.sh|Layer-by-layer size comparison before/after"
  "module-04|section-4.4|transfer-distroless-images.sh|Transfers distroless images with digest verification"
  "module-04|section-4.5|build-with-kaniko.sh|GitLab CI Kaniko job template"
  "module-04|section-4.5|setup-rootless-buildkit.sh|Configures rootless buildkitd for GitLab runner"
  "module-04|section-4.5|sync-images-skopeo.sh|Skopeo sync with digest verification and multi-arch"
  "module-04|section-4.5|verify-harbor-digests.sh|Daily digest verification against expected manifest"
  "module-04|section-4.5|setup-buildah-runner.sh|Configures GitLab Runner with Buildah"
  # Module 10
  "module-10|section-10.1|transfer-monitoring-images.sh|Transfers monitoring images with Trivy scan gate"
  "module-10|section-10.1|deploy-monitoring-stack.sh|Deploys Prometheus, Alertmanager, Grafana, Loki"
  "module-10|section-10.2|deploy-exporters.sh|Deploys node_exporter and cAdvisor via SSH"
  "module-10|section-10.2|add-service-target.sh|Adds Prometheus target with hot-reload"
  "module-10|section-10.3|create-silence.sh|Creates Alertmanager silence via API"
  "module-10|section-10.4|setup-grafana-provisioning.sh|Configures Grafana provisioning: datasources, dashboards"
  "module-10|section-10.5|deploy-loki-promtail.sh|Deploys Loki and Promtail to all hosts"
  "module-10|section-10.5|configure-log-retention.sh|Configures Loki retention and Docker log rotation"
  # Module 11
  "module-11|section-11.1|backup-all.sh|Unified backup: PostgreSQL, Harbor, Vault, GitLab, configs"
  "module-11|section-11.1|restore-postgres.sh|PostgreSQL restore with row-count verification"
  "module-11|section-11.1|test-backup-restore.sh|Backup verification in isolated test environment"
  "module-11|section-11.2|update-system-packages.sh|OS update from internal Nexus mirror"
  "module-11|section-11.2|update-docker-rolling.sh|Sequential Docker update (shared with §2.5)"
  "module-11|section-11.2|gitlab-upgrade-path.sh|GitLab upgrade path verification and preparation"
  "module-11|section-11.3|capacity-report.sh|Resource utilization report with 90-day trends"
  "module-11|section-11.3|harbor-gc.sh|Harbor GC via API with pre/post measurement"
  "module-11|section-11.5|full-restore-procedure.sh|Full infrastructure restore: DNS→Vault→Harbor→GitLab"
  "module-11|section-11.5|dr-test.sh|DR test framework: RPO/RTO measurement and report"
  "module-11|section-11.6|morning-check.sh|Morning status: alerts, hosts, containers, disk, backup"
  "module-11|section-11.6|check-cert-expiry.sh|Certificate expiry checker; 30d warn / 7d fail"
  "module-11|section-11.6|harbor-maintenance.sh|Biweekly: stale scans, unused images, GC status"
  # Module 12
  "module-12|section-12.1|check-trivy-db-age.sh|Trivy DB age check with Prometheus metric export"
  "module-12|section-12.1|conmon-report.sh|Monthly ConMon report for FISMA POA&M maintenance"
  "module-12|section-12.1|ssp-component-inventory.sh|SSP CM-8 component inventory (text + JSON)"
  "module-12|section-12.2|stig-check-docker.sh|DISA STIG automated check (CAT I/II/III findings)"
  "module-12|section-12.2|inventory-base-images.sh|Base image provenance report (shared with §9.1)"
  "module-12|section-12.2|cmmc-evidence-check.sh|CMMC Level 2 evidence artifact verification"
  "module-12|section-12.3|check-kev-exposure.sh|CISA KEV catalog cross-reference"
  "module-12|section-12.3|check-trivy-db-age.sh|Trivy DB freshness (shared with §12.1)"
  "module-12|section-12.3|verify-network-isolation.sh|Network zone isolation testing"
  "module-12|section-12.4|compliance-matrix.sh|NIST/CMMC/NIS2/ENISA cross-framework mapping"
  "module-12|section-12.4|tls-audit.sh|TLS version and cipher audit for all service endpoints"
  "module-12|section-12.4|sbom-generate.sh|CycloneDX/SPDX SBOM generation via Syft"
  # Appendix
  "appendix|appendix-a|generate-control-map.sh|Generates live NIST→C-block→script mapping with disk verification"
  "appendix|appendix-b|full-stig-assessment.sh|Runs all STIG checks; consolidated CAT I/II/III report"
  "appendix|appendix-c|list-scripts.sh|Auto-generates this companion scripts catalog from disk"
)

# ─── Verification pass ───────────────────────────────────────────────────────
verify_scripts() {
  echo "=== Script Verification ==="
  echo "Scripts base: $SCRIPTS_BASE"
  echo ""
  for entry in "${SCRIPTS[@]}"; do
    IFS='|' read -r module section script desc <<< "$entry"
    PATH_ON_DISK="$SCRIPTS_BASE/$module/$section/$script"
    ((TOTAL++))
    if [ ! -f "$PATH_ON_DISK" ]; then
      echo -e "$FAIL MISSING: $module/$section/$script"
      continue
    fi
    ISSUES=()
    head -1 "$PATH_ON_DISK" | grep -q "#!/usr/bin/env bash" || {
      ISSUES+=("no shebang"); ((MISSING_SHEBANG++)); }
    grep -q "set -euo pipefail" "$PATH_ON_DISK" 2>/dev/null || {
      ISSUES+=("no set -euo pipefail"); ((MISSING_STRICT++)); }
    [ -x "$PATH_ON_DISK" ] || {
      ISSUES+=("not executable"); ((NOT_EXECUTABLE++)); }
    if [ "${#ISSUES[@]}" -gt 0 ]; then
      echo -e "$WARN $module/$section/$script — ${ISSUES[*]}"
    else
      echo -e "$PASS $module/$section/$script"
    fi
  done
  echo ""
  echo "=== Verification Summary ==="
  echo "Total: $TOTAL | Missing shebang: $MISSING_SHEBANG | Missing strict: $MISSING_STRICT | Not executable: $NOT_EXECUTABLE"
}

# ─── Text output ─────────────────────────────────────────────────────────────
generate_text() {
  CURRENT_MOD=""
  for entry in "${SCRIPTS[@]}"; do
    IFS='|' read -r module section script desc <<< "$entry"
    ((TOTAL++))
    if [ "$module" != "$CURRENT_MOD" ]; then
      echo ""
      MOD_UPPER=$(echo "$module" | tr '[:lower:]' '[:upper:]' | tr '-' ' ')
      echo "── $MOD_UPPER ──────────────────────────────────────────"
      CURRENT_MOD="$module"
    fi
    SCRIPT_PATH="$SCRIPTS_BASE/$module/$section/$script"
    PRESENT=$([ -f "$SCRIPT_PATH" ] && echo "✓" || echo "✗ MISSING")
    printf "  %-45s %s\n" "$section/$script" "$PRESENT"
  done
  echo ""
  echo "Total scripts: $TOTAL"
}

# ─── Markdown output ─────────────────────────────────────────────────────────
generate_markdown() {
  local outfile="$REPORT_DIR/script-catalog-${TIMESTAMP}.md"
  {
    echo "# Companion Script Catalog"
    echo "Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ) | Total: ${#SCRIPTS[@]}"
    echo ""
    CURRENT_MOD=""
    for entry in "${SCRIPTS[@]}"; do
      IFS='|' read -r module section script desc <<< "$entry"
      if [ "$module" != "$CURRENT_MOD" ]; then
        MOD_TITLE=$(echo "$module" | sed 's/-/ /g' | awk '{for(i=1;i<=NF;i++) $i=toupper(substr($i,1,1)) substr($i,2); print}')
        echo ""; echo "## $MOD_TITLE"; echo ""
        echo "| Section | Script | Description | On Disk |"
        echo "|---|---|---|---|"
        CURRENT_MOD="$module"
      fi
      SCRIPT_PATH="$SCRIPTS_BASE/$module/$section/$script"
      PRESENT=$([ -f "$SCRIPT_PATH" ] && echo "✓" || echo "**MISSING**")
      echo "| \`$section\` | \`$script\` | $desc | $PRESENT |"
    done
  } > "$outfile"
  echo "Markdown written: $outfile"
}

# ─── CSV output ──────────────────────────────────────────────────────────────
generate_csv() {
  local outfile="$REPORT_DIR/script-catalog-${TIMESTAMP}.csv"
  echo "module,section,script,description,on_disk,executable" > "$outfile"
  for entry in "${SCRIPTS[@]}"; do
    IFS='|' read -r module section script desc <<< "$entry"
    SCRIPT_PATH="$SCRIPTS_BASE/$module/$section/$script"
    ON_DISK=$([ -f "$SCRIPT_PATH" ] && echo "yes" || echo "no")
    EXEC=$([ -x "$SCRIPT_PATH" ] && echo "yes" || echo "no")
    echo "\"$module\",\"$section\",\"$script\",\"$desc\",\"$ON_DISK\",\"$EXEC\""
  done >> "$outfile"
  echo "CSV written: $outfile (${#SCRIPTS[@]} scripts)"
}

# ─── JSON output ─────────────────────────────────────────────────────────────
generate_json() {
  local outfile="$REPORT_DIR/script-catalog-${TIMESTAMP}.json"
  python3 << PYEOF > "$outfile"
import json, os

scripts = []
missing = 0

data = """
$(printf '%s\n' "${SCRIPTS[@]}")
""".strip().split('\n')

for line in data:
    parts = line.split('|')
    if len(parts) != 4: continue
    module, section, script, desc = parts
    path = os.path.join('$SCRIPTS_BASE', module, section, script)
    on_disk = os.path.isfile(path)
    executable = os.access(path, os.X_OK) if on_disk else False
    if not on_disk: missing += 1
    scripts.append({
        "module": module, "section": section,
        "script": script, "description": desc,
        "on_disk": on_disk, "executable": executable,
        "path": f"{module}/{section}/{script}"
    })

result = {
    "generated_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
    "total": len(scripts),
    "missing": missing,
    "scripts": scripts
}
print(json.dumps(result, indent=2))
PYEOF
  echo "JSON written: $outfile (${#SCRIPTS[@]} scripts)"
}

# ─── Module count summary ─────────────────────────────────────────────────────
print_summary() {
  echo ""
  echo "=== Scripts by Module ==="
  declare -A MODULE_COUNTS=()
  for entry in "${SCRIPTS[@]}"; do
    IFS='|' read -r module _ _ _ <<< "$entry"
    MODULE_COUNTS["$module"]=$(( ${MODULE_COUNTS["$module"]:-0} + 1 ))
  done
  for mod in $(echo "${!MODULE_COUNTS[@]}" | tr ' ' '\n' | sort); do
    printf "  %-20s %d\n" "$mod" "${MODULE_COUNTS[$mod]}"
  done
  echo "  ─────────────────────────"
  printf "  %-20s %d\n" "TOTAL" "${#SCRIPTS[@]}"
}

# ─── Dispatch ────────────────────────────────────────────────────────────────
echo "=== Companion Scripts Catalog ==="
echo "Scripts base: $SCRIPTS_BASE"
echo "Format: $OUTPUT_FORMAT | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"

case "$OUTPUT_FORMAT" in
  verify)   verify_scripts ;;
  markdown) generate_markdown; print_summary ;;
  csv)      generate_csv; print_summary ;;
  json)     generate_json; print_summary ;;
  *)        generate_text; print_summary ;;
esac
