#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

RUNNER_CONFIG="${RUNNER_CONFIG:-/etc/gitlab-runner/config.toml}"
HARBOR_HOST="${HARBOR_HOST:-harbor.internal}"
CPU_LIMIT="${CPU_LIMIT:-2}"
MEMORY_LIMIT="${MEMORY_LIMIT:-4g}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ ! -f "$RUNNER_CONFIG" ] && fail "GitLab Runner config not found: $RUNNER_CONFIG"

log "=== GitLab Runner Security Hardening ==="
cp "$RUNNER_CONFIG" "${RUNNER_CONFIG}.bak"

python3 << PYEOF
import re

with open('$RUNNER_CONFIG', 'r') as f:
    content = f.read()

# Build hardened docker section
docker_section = '''  [runners.docker]
    image = "$HARBOR_HOST/infra/alpine:latest"
    privileged = false
    disable_entrypoint_overwrite = false
    oom_kill_disable = false
    disable_cache = false
    volumes = ["/cache"]
    shm_size = 0
    pull_policy = ["if-not-present"]
    allowed_images = ["$HARBOR_HOST/*"]
    allowed_services = ["$HARBOR_HOST/*"]
    cpus = "$CPU_LIMIT"
    memory = "$MEMORY_LIMIT"
    memory_swap = "$MEMORY_LIMIT"
    # Air-gap: no external registry access
    extra_hosts = []
    network_mode = "bridge"
'''

# Replace existing docker section
if '[runners.docker]' in content:
    content = re.sub(r'\[runners\.docker\].*?(?=\n\s*\[|\Z)',
                     docker_section.strip(), content, flags=re.DOTALL)
else:
    # Append to first runner section
    content = content.replace('[runners.cache]', docker_section + '\n  [runners.cache]', 1)

with open('$RUNNER_CONFIG', 'w') as f:
    f.write(content)

print('Runner config updated')
PYEOF

# Restart runner
systemctl restart gitlab-runner 2>/dev/null || gitlab-runner restart 2>/dev/null || true
sleep 3

if systemctl is-active --quiet gitlab-runner 2>/dev/null; then
  echo -e "${GREEN}[PASS]${NC} Runner restarted with security hardening"
else
  echo -e "${YELLOW}[WARN]${NC} Verify runner: gitlab-runner status"
fi

log "Applied:"
log "  privileged=false | allowed_images=Harbor only | CPU=$CPU_LIMIT | Memory=$MEMORY_LIMIT"
log "  pull_policy=if-not-present (no internet pulls)"
