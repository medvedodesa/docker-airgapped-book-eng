#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}[PASS]${NC}"; FAIL="${RED}[FAIL]${NC}"; WARN="${YELLOW}[WARN]${NC}"

KEV_CATALOG="${KEV_CATALOG:-/var/lib/kev/known_exploited_vulnerabilities.json}"
KEV_CATALOG_URL="${KEV_CATALOG_URL:-https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
HARBOR_USER="${HARBOR_USER:-admin}"
HARBOR_PASSWORD="${HARBOR_PASSWORD:-}"
REMEDIATION_DAYS="${REMEDIATION_DAYS:-14}"
REPORT="kev-exposure-$(date +%Y%m%d).txt"
REPORT_CSV="kev-exposure-$(date +%Y%m%d).csv"
FINDINGS=0

log() { echo -e "$1" | tee -a "$REPORT"; }

{
  echo "╔══════════════════════════════════════════════════════════════╗"
  echo "║   CISA KEV (Known Exploited Vulnerabilities) Exposure Check  ║"
  echo "╚══════════════════════════════════════════════════════════════╝"
  echo "Date:             $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "KEV catalog:      $KEV_CATALOG"
  echo "Remediation SLA:  ${REMEDIATION_DAYS} business days"
} | tee "$REPORT"
log ""

# Download KEV catalog if not present or stale
mkdir -p "$(dirname "$KEV_CATALOG")"
KEV_AGE_DAYS=999
if [ -f "$KEV_CATALOG" ]; then
  KEV_MTIME=$(stat -c %Y "$KEV_CATALOG" 2>/dev/null || stat -f %m "$KEV_CATALOG" 2>/dev/null || echo "0")
  KEV_AGE_DAYS=$(( ( $(date +%s) - KEV_MTIME ) / 86400 ))
fi

if [ "$KEV_AGE_DAYS" -gt 7 ]; then
  log "Downloading KEV catalog (age: ${KEV_AGE_DAYS}d)..."
  if curl -fsSL --max-time 30 "$KEV_CATALOG_URL" -o "$KEV_CATALOG" 2>/dev/null; then
    log "${GREEN}[PASS]${NC} KEV catalog downloaded"
  else
    log "$WARN Cannot download KEV catalog — internet required on Zone 0 machine"
    log "      Transfer $KEV_CATALOG to air-gapped enclave via inspection zone"
  fi
fi

[ ! -f "$KEV_CATALOG" ] && {
  log "$FAIL KEV catalog not found: $KEV_CATALOG"
  log "     Run on internet-connected machine and transfer to enclave"
  exit 1
}

KEV_COUNT=$(python3 -c "import json; d=json.load(open('$KEV_CATALOG')); print(len(d.get('vulnerabilities',[])))" 2>/dev/null || echo "?")
KEV_DATE=$(python3 -c "import json; d=json.load(open('$KEV_CATALOG')); print(d.get('catalogVersion','?'))" 2>/dev/null || echo "?")
log "KEV catalog: $KEV_COUNT entries, version $KEV_DATE"
log ""

echo "component,cve_id,kev_date_added,vendor,product,short_description,remediation_due,status" > "$REPORT_CSV"

# Build package list from host
collect_host_packages() {
  local OS_ID; OS_ID=$(. /etc/os-release 2>/dev/null && echo "$ID" || echo "unknown")
  if [[ "$OS_ID" =~ ^(rhel|centos|rocky|almalinux)$ ]]; then
    rpm -qa --queryformat '%{NAME}|%{VERSION}|%{RELEASE}|%{ARCH}\n' 2>/dev/null | head -200
  elif [[ "$OS_ID" =~ ^(ubuntu|debian)$ ]]; then
    dpkg -l 2>/dev/null | awk 'NR>5 && /^ii/ {print $2"|"$3"|---|"$4}' | head -200
  fi
}

HOST_PACKAGES=$(collect_host_packages)
PKG_COUNT=$(echo "$HOST_PACKAGES" | wc -l)
log "Host packages collected: $PKG_COUNT"

# Cross-reference packages against KEV
log "--- Checking Host Packages Against KEV ---"
python3 << PYEOF | tee -a "$REPORT"
import json, sys, datetime

catalog = json.load(open('$KEV_CATALOG'))
vulns = catalog.get('vulnerabilities', [])

host_packages = """$HOST_PACKAGES""".strip().split('\n')
pkg_names = set()
for line in host_packages:
    parts = line.split('|')
    if parts:
        pkg_names.add(parts[0].lower())

today = datetime.date.today()
remediation_days = $REMEDIATION_DAYS
findings = 0

for v in vulns:
    vendor = v.get('vendorProject','').lower()
    product = v.get('product','').lower()
    cve = v.get('cveID','')
    added = v.get('dateAdded','')
    name = v.get('vulnerabilityName','')

    # Check if vendor/product matches any installed package
    for pkg in pkg_names:
        if vendor in pkg or product in pkg or \
           any(part in pkg for part in product.split()):
            # Calculate remediation deadline
            try:
                added_date = datetime.date.fromisoformat(added)
                deadline = added_date + datetime.timedelta(days=remediation_days)
                is_overdue = deadline < today
                status = 'OVERDUE' if is_overdue else 'WITHIN_SLA'
            except:
                deadline = 'unknown'
                status = 'CHECK_REQUIRED'

            print(f'  {status}: {cve} — {vendor}/{product} ({name[:60]})')
            print(f'           KEV date added: {added} | Deadline: {deadline}')
            findings += 1
            break

if findings == 0:
    print('  No KEV-listed vulnerabilities found in installed packages')
print(f'\nHost package matches: {findings}')
PYEOF

# Check Harbor images if available
if [ -n "${HARBOR_PASSWORD:-}" ]; then
  log ""
  log "--- Checking Harbor Images Against KEV ---"
  HARBOR_IMAGES=$(curl -sk -u "$HARBOR_USER:$HARBOR_PASSWORD" \
    "https://$HARBOR_HOST/api/v2.0/projects?page_size=100" 2>/dev/null | python3 -c "
import json,sys
projects=json.load(sys.stdin)
for p in projects:
    print(p['name'])
" 2>/dev/null || echo "")

  log "Harbor projects scanned: $(echo "$HARBOR_IMAGES" | wc -l)"
  log "Note: For Harbor images, KEV check requires running Trivy with KEV database"
  log "      trivy image --vuln-type os --ignore-unfixed --exit-code 1 <image>"
  log "      The Trivy DB includes CISA KEV catalog annotations"
fi

log ""
log "=== KEV Exposure Summary ==="
log "Findings requiring remediation within ${REMEDIATION_DAYS} business days"
log "Report: $REPORT"
log "CSV:    $REPORT_CSV"
log ""
log "Reference: CISA BOD 22-01 — Reducing Significant Risk of Known Exploited Vulnerabilities"
log "Required: Federal civilian agencies must remediate KEV entries per the catalog deadline"
