#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

FINDINGS=0
DANGEROUS_CAPS=("SYS_ADMIN" "NET_ADMIN" "SYS_PTRACE" "SYS_MODULE" "DAC_OVERRIDE" "DAC_READ_SEARCH" "SYS_RAWIO" "SETUID" "SETGID")

echo "=== Per-Container Security Audit ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || {
  echo -e "${RED}[FAIL]${NC} Docker not available"
  exit 1
}

CONTAINERS=$(docker ps -q 2>/dev/null || echo "")
if [ -z "$CONTAINERS" ]; then
  echo "No running containers"
  exit 0
fi

printf "%-25s %-10s %-12s %-10s %-12s %-15s\n" \
  "CONTAINER" "USER" "PRIVILEGED" "NO_PRIV_ESC" "SECCOMP" "CAPS_ADDED"
printf "%-25s %-10s %-12s %-10s %-12s %-15s\n" \
  "---------" "----" "----------" "-----------" "-------" "----------"

for cid in $CONTAINERS; do
  NAME=$(docker inspect "$cid" --format '{{.Name}}' | sed 's|^/||')
  USER=$(docker inspect "$cid" --format '{{.Config.User}}' || echo "")
  [ -z "$USER" ] && USER="root(default)"
  PRIVILEGED=$(docker inspect "$cid" --format '{{.HostConfig.Privileged}}')
  NO_NEW_PRIV=$(docker inspect "$cid" --format '{{.HostConfig.SecurityOpt}}' | grep -o "no-new-privileges" || echo "false")
  SECCOMP=$(docker inspect "$cid" --format '{{.HostConfig.SecurityOpt}}' | \
    grep -o "seccomp=[^ ]*" | cut -d= -f2 || echo "")
  [ -z "$SECCOMP" ] && SECCOMP="default"
  CAPS=$(docker inspect "$cid" --format '{{.HostConfig.CapAdd}}' | tr -d '[]' | tr ' ' '\n' | grep -v "^$" || echo "none")

  # Assess
  FINDING=""
  [ "$PRIVILEGED" = "true" ] && FINDING="${RED}PRIVILEGED${NC}"

  # Check dangerous caps
  DANGEROUS_FOUND=()
  for cap in $CAPS; do
    for dcap in "${DANGEROUS_CAPS[@]}"; do
      [ "$cap" = "$dcap" ] && DANGEROUS_FOUND+=("$cap")
    done
  done
  [ "${#DANGEROUS_FOUND[@]}" -gt 0 ] && FINDING="${FINDING:+$FINDING,}${YELLOW}CAPS:${DANGEROUS_FOUND[*]}${NC}"

  [ "$SECCOMP" = "unconfined" ] && FINDING="${FINDING:+$FINDING,}${YELLOW}SECCOMP_OFF${NC}"

  if [ -n "$FINDING" ]; then
    ((FINDINGS++))
    echo -e "${RED}[FIND]${NC} $NAME"
    echo -e "  Privileged:      $PRIVILEGED"
    echo -e "  User:            $USER"
    echo -e "  Caps added:      ${CAPS:-none}"
    echo -e "  No-new-privs:    ${NO_NEW_PRIV:-false}"
    echo -e "  Seccomp:         $SECCOMP"

    # Mounts
    MOUNTS=$(docker inspect "$cid" --format '{{range .Mounts}}{{.Source}}→{{.Destination}} {{end}}')
    [ -n "$MOUNTS" ] && echo -e "  Mounts:          $MOUNTS"
    echo -e "  Finding:         $FINDING"
    echo ""
  else
    printf "%-25s %-10s %-12s %-10s %-12s %-15s\n" \
      "${NAME:0:25}" "${USER:0:10}" "$PRIVILEGED" "${NO_NEW_PRIV:-false}" "$SECCOMP" "${CAPS:0:15}"
  fi
done

echo ""
echo "Total findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
