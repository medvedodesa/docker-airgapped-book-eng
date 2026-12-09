# Runbook: Disk Full

**Last reviewed:** YYYY-MM-DD (review at least every 6 months)

**Symptom:** `DiskSpaceCritical` alert (less than 5% free) or `DiskSpaceLow` alert (less than 15% free). Services may fail with write errors.

**Severity:** P1 for `DiskSpaceCritical`, P2 for `DiskSpaceLow`.

---

## 1. Diagnosis (2 minutes)

```bash
# Identify the full filesystem
df -h | sort -k5 -rh | head -10

# Find the largest directories
du -sh /var/lib/docker/* 2>/dev/null | sort -rh | head -10
du -sh /var/log/* 2>/dev/null | sort -rh | head -10
du -sh /data/harbor/* 2>/dev/null | sort -rh | head -10
du -sh /var/opt/gitlab/* 2>/dev/null | sort -rh | head -10

# Docker space usage (images, containers, volumes, build cache)
docker system df
```

---

## 2. Immediate Actions to Free Space

### Option A: Docker (first)

```bash
# Remove stopped containers, dangling images and build cache
docker system prune -f

# Check how much was freed
df -h /var/lib/docker
```

> **Do not** run `docker system prune --volumes` during an incident. It deletes every volume not attached to a running container — including database volumes of services that are currently stopped. Review `docker volume ls -f dangling=true` and remove volumes individually, only when you know what they contain.

### Option B: Harbor garbage collection

```bash
bash harbor-gc.sh

# After GC
df -h /data/harbor
```

### Option C: Logs

```bash
# Docker log size per container
find /var/lib/docker/containers -name "*.log" \
  -exec du -sh {} \; 2>/dev/null | sort -rh | head -10

# Truncate the log of a specific container (safe)
truncate -s 0 /var/lib/docker/containers/<id>/*.log

# System journal
journalctl --disk-usage
journalctl --vacuum-size=500M
```

Before truncating logs on a system under audit, confirm they have already been shipped to Loki/SIEM — audit records must be retained (AU-11).

### Option D: Temporary files and archives

```bash
# Old backups (keep only the 3 most recent) — only if copies exist on separate media
ls -t /var/backups/*.tar | tail -n +4 | xargs rm -f

# Old transfer bundle archives
find /tmp /opt -name "*.tar.gz" -mtime +7 -delete 2>/dev/null
```

---

## 3. Permanent Fix

If the space was freed only temporarily, schedule:

```bash
# 1. Configure Harbor retention policies, if not yet in place (section 9.5)
bash setup-harbor-retention.sh

# 2. Configure Docker log rotation.
#    Edit a copy of daemon.json and make sure it contains:
#      "log-driver": "json-file",
#      "log-opts": { "max-size": "100m", "max-file": "5" }
#    Never append to /etc/docker/daemon.json with "cat >>" — a second JSON
#    object makes the file invalid and dockerd will not start.
cp /etc/docker/daemon.json ./daemon.json
vi ./daemon.json
bash apply-daemon-config.sh ./daemon.json    # validates, backs up, applies (section 2.3)

# 3. Schedule regular Harbor GC
echo "0 2 * * 0 root /opt/scripts/harbor-gc.sh" >> /etc/crontab
```

Log rotation settings apply only to containers created after the change; recreate the affected containers.

---

## 4. Extend the Disk (if space cannot be freed)

```bash
# Step 1: identify the volume
lsblk

# Step 2: extend the logical volume and resize the filesystem in one step (LVM; works for XFS and ext4)
lvextend -r -L +50G /dev/vg0/data

# Step 3: verify
df -h
```

---

## 5. Resolution Criteria

- `df -h` shows less than 80% used on the affected filesystem
- The `DiskSpaceCritical` / `DiskSpaceLow` alert has resolved
- `predict_linear` in Grafana (`capacity-dashboard.json`) shows more than 30 days until exhaustion

---

## 6. Post-Incident Review

Record:
- What consumed the space (logs, images, backups)
- How long the disk had been filling up (Grafana data)
- Which retention policies were missing or not working
