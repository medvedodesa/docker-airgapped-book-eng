#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

prompt() { echo -en "${BLUE}$1${NC} [default: $2]: "; }

read_int() {
  local val
  read -r val
  echo "${val:-$1}"
}

echo -e "${GREEN}=== Air Gap Enclave Storage Calculator ===${NC}"
echo "Answers will determine minimum storage requirements per component."
echo ""

prompt "Average Docker image size (GB)" "2"; AVG_IMAGE_GB=$(read_int 2)
prompt "Number of unique images to store in Harbor" "50"; TOTAL_IMAGES=$(read_int 50)
prompt "Number of tags per image (retention)" "5"; TAGS_PER_IMAGE=$(read_int 5)
prompt "Harbor blob redundancy factor (1=none, 2=replica)" "1"; HARBOR_REDUNDANCY=$(read_int 1)
prompt "Number of Docker worker nodes" "3"; NODE_COUNT=$(read_int 3)
prompt "GitLab artifacts retention days" "90"; GITLAB_RETENTION=$(read_int 90)
prompt "Average GitLab artifact size per pipeline run (MB)" "500"; GITLAB_ARTIFACT_MB=$(read_int 500)
prompt "Pipeline runs per day" "20"; PIPELINES_PER_DAY=$(read_int 20)
prompt "Vault storage (secrets, PKI, audit logs in GB)" "10"; VAULT_GB=$(read_int 10)
prompt "OS + system reserved per host (GB)" "50"; OS_RESERVED_GB=$(read_int 50)

echo ""
echo -e "${GREEN}=== Calculated Requirements ===${NC}"
echo ""

# Harbor
HARBOR_IMAGES_GB=$(( TOTAL_IMAGES * TAGS_PER_IMAGE * AVG_IMAGE_GB * HARBOR_REDUNDANCY ))
HARBOR_DB_GB=5  # PostgreSQL metadata
HARBOR_TOTAL=$(( HARBOR_IMAGES_GB + HARBOR_DB_GB + 20 ))  # +20 overhead
echo -e "${YELLOW}Harbor Registry:${NC}"
echo "  Blob storage:      $HARBOR_IMAGES_GB GB  ($TOTAL_IMAGES images × $TAGS_PER_IMAGE tags × ${AVG_IMAGE_GB}GB × ${HARBOR_REDUNDANCY}x)"
echo "  PostgreSQL + logs: $HARBOR_DB_GB GB"
echo "  Overhead buffer:   20 GB"
echo "  TOTAL:             $HARBOR_TOTAL GB"
echo ""

# GitLab
GITLAB_ARTIFACTS_GB=$(( PIPELINES_PER_DAY * GITLAB_RETENTION * GITLAB_ARTIFACT_MB / 1024 ))
GITLAB_REPOS_GB=50   # Git repo storage estimate
GITLAB_TOTAL=$(( GITLAB_ARTIFACTS_GB + GITLAB_REPOS_GB + 20 ))
echo -e "${YELLOW}GitLab:${NC}"
echo "  Artifacts:         $GITLAB_ARTIFACTS_GB GB  (${PIPELINES_PER_DAY} runs/day × ${GITLAB_RETENTION} days × ${GITLAB_ARTIFACT_MB}MB)"
echo "  Git repositories:  $GITLAB_REPOS_GB GB"
echo "  Overhead:          20 GB"
echo "  TOTAL:             $GITLAB_TOTAL GB"
echo ""

# Vault
echo -e "${YELLOW}Vault:${NC}"
echo "  Secrets + PKI:     $VAULT_GB GB"
echo ""

# Per-node storage
NODE_STORAGE=$(( AVG_IMAGE_GB * 10 + OS_RESERVED_GB ))  # 10 cached images + OS
NODES_TOTAL=$(( NODE_STORAGE * NODE_COUNT ))
echo -e "${YELLOW}Docker Worker Nodes (${NODE_COUNT} nodes):${NC}"
echo "  Per node:          $NODE_STORAGE GB  (10 cached images + ${OS_RESERVED_GB}GB OS)"
echo "  TOTAL:             $NODES_TOTAL GB"
echo ""

# Grand total
GRAND_TOTAL=$(( HARBOR_TOTAL + GITLAB_TOTAL + VAULT_GB + NODES_TOTAL ))
GRAND_TOTAL_WITH_BUFFER=$(( GRAND_TOTAL * 130 / 100 ))  # 30% buffer

echo -e "${GREEN}=== Grand Total ===${NC}"
echo "  Infrastructure:    $GRAND_TOTAL GB"
echo "  With 30% buffer:   $GRAND_TOTAL_WITH_BUFFER GB  ← provision this amount"
echo ""
echo -e "${YELLOW}Note:${NC} Provision monitoring at 75% utilization. Alert at 80%. Never exceed 90%."
echo "      Run harbor-storage-report.sh weekly. Review calculator quarterly."

# Save report
REPORT="storage-plan-$(date +%Y%m%d).txt"
{
  echo "Storage Plan — $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Harbor: $HARBOR_TOTAL GB | GitLab: $GITLAB_TOTAL GB | Vault: $VAULT_GB GB"
  echo "Nodes ($NODE_COUNT): $NODES_TOTAL GB"
  echo "TOTAL WITH BUFFER: $GRAND_TOTAL_WITH_BUFFER GB"
} > "$REPORT"
echo ""
echo "Report saved: $REPORT"
