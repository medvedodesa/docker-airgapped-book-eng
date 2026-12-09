#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
FAIL="${RED}[FAIL]${NC}"; PASS="${GREEN}[PASS]${NC}"; WARN="${YELLOW}[WARN]${NC}"

FINDINGS=0
DANGEROUS_CAPS=("SYS_ADMIN" "NET_ADMIN" "SYS_PTRACE" "SYS_MODULE" "DAC_OVERRIDE" "SYS_RAWIO" "MKNOD" "AUDIT_WRITE" "NET_BIND_SERVICE")
SENSITIVE_PATHS=("/etc" "/var/lib/docker" "/proc" "/sys" "/run" "/root" "/home" "/usr/bin" "/bin" "/sbin")

echo "=== Container Hardening Check ==="
echo "Host: $(hostname) | Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""

command -v docker &>/dev/null && docker info &>/dev/null 2>&1 || {
  echo -e "${RED}[ERROR]${NC} Docker not available"
  exit 1
}

CONTAINERS=$(docker ps -q 2>/dev/null || echo "")
if [ -z "$CONTAINERS" ]; then
  echo "No running containers"
  exit 0
fi

for cid in $CONTAINERS; do
  NAME=$(docker inspect "$cid" --format '{{.Name}}' | sed 's|^/||')
  IMAGE=$(docker inspect "$cid" --format '{{.Config.Image}}')
  CONTAINER_FINDINGS=0

  echo "--- Container: $NAME ($IMAGE) ---"

  # Check 1: --privileged
  PRIV=$(docker inspect "$cid" --format '{{.HostConfig.Privileged}}')
  if [ "$PRIV" = "true" ]; then
    echo -e "$FAIL privileged=true — full host kernel access, eliminates container isolation"
    ((CONTAINER_FINDINGS++))
  else
    echo -e "$PASS privileged=false"
  fi

  # Check 2: Dangerous capabilities
  CAPS_RAW=$(docker inspect "$cid" --format '{{.HostConfig.CapAdd}}' | tr -d '[]' || echo "")
  for cap in $CAPS_RAW; do
    for dcap in "${DANGEROUS_CAPS[@]}"; do
      if [ "$cap" = "$dcap" ]; then
        echo -e "$FAIL CapAdd: $cap — dangerous capability grants elevated host access"
        ((CONTAINER_FINDINGS++))
      fi
    done
  done
  [ -z "$CAPS_RAW" ] && echo -e "$PASS No extra capabilities added"

  # Check 3: Running as root (UID 0)
  CONTAINER_USER=$(docker inspect "$cid" --format '{{.Config.User}}')
  if [ -z "$CONTAINER_USER" ] || [ "$CONTAINER_USER" = "root" ] || [ "$CONTAINER_USER" = "0" ]; then
    echo -e "$WARN User: ${CONTAINER_USER:-root(default)} — containers should run as non-root"
    ((CONTAINER_FINDINGS++)) 2>/dev/null || true
  else
    echo -e "$PASS User: $CONTAINER_USER"
  fi

  # Check 4: no-new-privileges
  SEC_OPT=$(docker inspect "$cid" --format '{{.HostConfig.SecurityOpt}}' || echo "")
  if echo "$SEC_OPT" | grep -q "no-new-privileges"; then
    echo -e "$PASS no-new-privileges: set"
  else
    echo -e "$WARN no-new-privileges: not set — processes can gain additional privileges via setuid binaries"
  fi

  # Check 5: Seccomp profile
  if echo "$SEC_OPT" | grep -q "seccomp=unconfined"; then
    echo -e "$FAIL seccomp=unconfined — all syscalls allowed, defeats kernel attack surface reduction"
    ((CONTAINER_FINDINGS++))
  elif echo "$SEC_OPT" | grep -q "seccomp="; then
    PROFILE=$(echo "$SEC_OPT" | grep -o "seccomp=[^ ]*" | cut -d= -f2)
    echo -e "$PASS seccomp: custom profile ($PROFILE)"
  else
    echo -e "$PASS seccomp: default Docker profile"
  fi

  # Check 6: Sensitive mounts
  MOUNTS=$(docker inspect "$cid" --format '{{range .Mounts}}{{.Source}}|{{.Destination}}|{{.Mode}} {{end}}' || echo "")
  for mount_entry in $MOUNTS; do
    SRC=$(echo "$mount_entry" | cut -d'|' -f1)
    DST=$(echo "$mount_entry" | cut -d'|' -f2)
    MODE=$(echo "$mount_entry" | cut -d'|' -f3)

    for spath in "${SENSITIVE_PATHS[@]}"; do
      if [[ "$SRC" == "$spath" ]] || [[ "$SRC" == "$spath/"* ]]; then
        if [ "$MODE" = "rw" ] || [ "$MODE" = "" ]; then
          echo -e "$FAIL Sensitive mount (rw): $SRC → $DST"
          ((CONTAINER_FINDINGS++))
        else
          echo -e "$WARN Sensitive mount (ro): $SRC → $DST"
        fi
        break
      fi
    done

    # Docker socket mount is especially dangerous
    if [[ "$SRC" == "/var/run/docker.sock" ]]; then
      echo -e "$FAIL docker.sock mounted — full Docker daemon access from container"
      ((CONTAINER_FINDINGS++))
    fi
  done

  if [ "$CONTAINER_FINDINGS" -eq 0 ]; then
    echo -e "$PASS No hardening issues found"
  else
    ((FINDINGS += CONTAINER_FINDINGS))
  fi
  echo ""
done

echo "=== Summary ==="
echo "Total findings: $FINDINGS"
[ "$FINDINGS" -gt 0 ] && exit 1 || exit 0
