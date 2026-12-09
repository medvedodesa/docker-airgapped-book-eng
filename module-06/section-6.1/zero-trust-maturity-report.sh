#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; BLUE='\033[0;34m'; NC='\033[0m'

ASSESSMENT_JSON="${1:-}"
REPORT_FILE="zero-trust-maturity-report-$(date +%Y%m%d).txt"
TARGET_LEVEL="${TARGET_LEVEL:-4}"

log() { echo -e "$1" | tee -a "$REPORT_FILE"; }

# Run assessment if no JSON provided
if [ -z "$ASSESSMENT_JSON" ] || [ ! -f "$ASSESSMENT_JSON" ]; then
  ASSESSMENT_JSON="zero-trust-assessment-$(hostname)-$(date +%Y%m%d).json"
  if [ ! -f "$ASSESSMENT_JSON" ]; then
    SCRIPT_DIR="$(dirname "$0")"
    if [ -f "$SCRIPT_DIR/zero-trust-assessment.sh" ]; then
      log "${YELLOW}Running fresh assessment...${NC}"
      bash "$SCRIPT_DIR/zero-trust-assessment.sh" 2>&1 | tee /dev/stderr
    fi
  fi
fi

{
  echo "=================================================="
  echo " ZERO TRUST MATURITY REPORT"
  echo "=================================================="
  echo "Generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Host:      $(hostname)"
  echo "Reference: CISA Zero Trust Maturity Model v2.0"
  echo "Target:    Level $TARGET_LEVEL/5"
  echo ""
} | tee "$REPORT_FILE"

# Parse assessment JSON
if [ -f "$ASSESSMENT_JSON" ]; then
  python3 -c "
import json, sys

with open('$ASSESSMENT_JSON') as f:
    data = json.load(f)

domains = data.get('domains', {})
avg = data.get('average_level', 0)
target = $TARGET_LEVEL

print('CURRENT STATE')
print('=============')
level_names = {1: 'Initial', 2: 'Advanced', 3: 'Optimized (basic)', 4: 'Optimized', 5: 'Optimal'}
for domain, level in domains.items():
    bar = '█' * level + '░' * (5 - level)
    status = '✓' if level >= target else '!'
    print(f'  [{status}] {domain:<15} [{bar}] Level {level}/5 ({level_names.get(level, \"\")})')

print()
print(f'  Average level: {avg}/5')
print()

# Gap analysis
print('GAP ANALYSIS (vs Target Level $TARGET_LEVEL)')
print('============================================')
gaps = [(d, l) for d, l in domains.items() if l < target]
if not gaps:
    print('  No gaps — target maturity level achieved in all domains')
else:
    for domain, level in sorted(gaps, key=lambda x: x[1]):
        gap = target - level
        print(f'  {domain}: Gap of {gap} level(s) (current: {level}, target: {target})')

print()
print('PRIORITIZED REMEDIATION')
print('========================')
# Sort by gap size (largest gap = highest priority)
priorities = [(d, target - l, l) for d, l in domains.items() if l < target]
priorities.sort(key=lambda x: -x[1])
for i, (domain, gap, current) in enumerate(priorities, 1):
    print(f'  Priority {i}: {domain} (level {current} → {target})')
    if domain == 'Identity' and current < 3:
        print('    → Deploy SPIRE Server+Agent, register all workloads')
        print('    → Configure Vault for secrets, enable Harbor LDAP auth')
    elif domain == 'Network' and current < 3:
        print('    → Implement mTLS between all services (module 5.3)')
        print('    → Verify air gap isolation: run check-isolation.sh')
    elif domain == 'Device' and current < 3:
        print('    → Set SELinux to Enforcing, enable FIPS 140')
        print('    → Disable SSH password authentication')
    elif domain == 'Application' and current < 3:
        print('    → Configure Cosign signing in CI/CD pipeline')
        print('    → Enable Harbor content trust and Trivy block policy')
    elif domain == 'Data' and current < 3:
        print('    → Deploy Vault, migrate all secrets from plaintext configs')
        print('    → Verify encryption at rest for sensitive data volumes')

if not priorities:
    print('  No remediation required — all domains meet target level $TARGET_LEVEL')
" 2>/dev/null | tee -a "$REPORT_FILE"
else
  echo -e "${YELLOW}[WARN]${NC} No assessment JSON found — run zero-trust-assessment.sh first" | tee -a "$REPORT_FILE"
fi

{
  echo ""
  echo "=================================================="
  echo " END OF REPORT"
  echo "=================================================="
} | tee -a "$REPORT_FILE"

echo ""
echo -e "${GREEN}[INFO]${NC} Report saved: $REPORT_FILE"
