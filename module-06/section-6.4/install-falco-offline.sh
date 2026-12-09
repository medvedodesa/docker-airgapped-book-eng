#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

BUNDLE_DIR="${1:-./falco-bundle}"
INSTALL_MODE="${INSTALL_MODE:-ebpf}"  # "ebpf" or "module"
FALCO_LOG="${FALCO_LOG:-/var/log/falco.log}"

log()  { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; exit 1; }

[ "$(id -u)" -ne 0 ] && fail "Must run as root"
[ ! -d "$BUNDLE_DIR" ] && fail "Bundle directory not found: $BUNDLE_DIR"

log "=== Falco Offline Installation ==="
log "Bundle: $BUNDLE_DIR | Mode: $INSTALL_MODE"

# Verify bundle
if [ -f "$BUNDLE_DIR/SHA256SUMS" ]; then
  log "Verifying bundle integrity..."
  pushd "$BUNDLE_DIR" > /dev/null
  sha256sum --check SHA256SUMS --quiet || fail "Bundle integrity check FAILED"
  popd > /dev/null
fi

# Install package
OS_ID=$(. /etc/os-release 2>/dev/null && echo "$ID" || echo "unknown")

if [[ "$OS_ID" =~ ^(rhel|centos|rocky|almalinux)$ ]]; then
  PKG=$(find "$BUNDLE_DIR" -name "falco*.rpm" 2>/dev/null | sort -V | tail -1 || true)
  [ -z "$PKG" ] && fail "Falco RPM not found in $BUNDLE_DIR"
  log "Installing Falco RPM: $(basename "$PKG")"
  rpm -ivh "$PKG" 2>&1 || rpm -Uvh "$PKG" 2>&1
else
  PKG=$(find "$BUNDLE_DIR" -name "falco*.deb" 2>/dev/null | sort -V | tail -1 || true)
  [ -z "$PKG" ] && fail "Falco DEB not found in $BUNDLE_DIR"
  log "Installing Falco DEB: $(basename "$PKG")"
  dpkg -i "$PKG" 2>&1
fi

log "Falco installed: $(falco --version 2>/dev/null | head -1 || echo 'version unknown')"

# Configure kernel driver
case "$INSTALL_MODE" in
  ebpf)
    log "Configuring eBPF mode..."
    PROBE_FILE=$(find "$BUNDLE_DIR" -name "*.bpf.o" -o -name "falco*.bpf" 2>/dev/null | head -1 || true)
    if [ -n "$PROBE_FILE" ]; then
      mkdir -p /root/.falco
      cp "$PROBE_FILE" /root/.falco/
      log "eBPF probe installed from bundle"
    else
      warn "Pre-compiled eBPF probe not found in bundle — Falco will try to load it at startup"
    fi
    echo "FALCO_BPF_PROBE=" >> /etc/sysconfig/falco 2>/dev/null || \
    echo "FALCO_BPF_PROBE=" >> /etc/default/falco 2>/dev/null || true
    ;;
  module)
    log "Loading kernel module..."
    KO_FILE=$(find "$BUNDLE_DIR" -name "falco.ko" 2>/dev/null | head -1 || true)
    if [ -n "$KO_FILE" ]; then
      insmod "$KO_FILE" 2>/dev/null || \
        warn "Module load failed — may need matching kernel headers"
    else
      warn "falco.ko not found in bundle — Falco will compile at startup (requires kernel-devel)"
    fi
    ;;
esac

# Configure falco.yaml for JSON output and alert forwarding
FALCO_CONFIG="/etc/falco/falco.yaml"
[ ! -f "$FALCO_CONFIG" ] && fail "falco.yaml not found after installation"

# Backup original config
cp "$FALCO_CONFIG" "${FALCO_CONFIG}.orig"

# Update key settings
python3 << EOF
import yaml

with open('$FALCO_CONFIG') as f:
    config = yaml.safe_load(f)

# JSON output for log parsing
config['json_output'] = True
config['json_include_output_property'] = True
config['json_include_tags_property'] = True

# Log to file
config['file_output'] = {'enabled': True, 'keep_alive': False, 'filename': '$FALCO_LOG'}

# Also log to stdout for journald
config['stdout_output'] = {'enabled': True}

# Program output for alert handler
config['program_output'] = {
    'enabled': True,
    'keep_alive': False,
    'program': 'falco-alert-handler.sh'
}

# Tune syscall drop behavior
config['syscall_event_drops'] = {'actions': ['log', 'alert'], 'rate': 0.03333, 'max_burst': 1}

with open('$FALCO_CONFIG', 'w') as f:
    yaml.dump(config, f, default_flow_style=False)

print('falco.yaml configured')
EOF

touch "$FALCO_LOG"
chmod 640 "$FALCO_LOG"

# Enable and start service
systemctl daemon-reload
systemctl enable falco 2>/dev/null || systemctl enable falco-bpf 2>/dev/null || true
systemctl start falco 2>/dev/null || systemctl start falco-bpf 2>/dev/null || true

RETRIES=10
while ! systemctl is-active --quiet falco 2>/dev/null && \
      ! systemctl is-active --quiet falco-bpf 2>/dev/null && \
      [ "$RETRIES" -gt 0 ]; do
  sleep 2; ((RETRIES--))
done

if [ "$RETRIES" -gt 0 ]; then
  echo -e "${GREEN}[PASS]${NC} Falco running"
  log "Alerts → $FALCO_LOG (JSON format)"
else
  warn "Falco did not start within timeout — check: journalctl -u falco"
fi
