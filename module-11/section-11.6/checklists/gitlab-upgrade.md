# Checklist: GitLab Upgrade

**Version:** __________ → __________  
**Date:**    __________  
**Engineer:** __________  
**Change ticket:** __________  

---

## Preparation (3–7 days ahead)

- [ ] Check the upgrade path: `bash gitlab-upgrade-path.sh <current> <target>`
- [ ] Confirm that all required intermediate versions have been transferred into the enclave
- [ ] Review the target version's release notes for breaking changes
- [ ] Test the upgrade in the test environment against a copy of the production database
- [ ] Notify users of the planned maintenance window

## Immediately Before the Upgrade

- [ ] Create a full backup: `gitlab-backup create`
- [ ] Back up `/etc/gitlab/gitlab.rb` and `/etc/gitlab/gitlab-secrets.json` (not included in `gitlab-backup`)
- [ ] Confirm the backup completed: `ls -la /var/opt/gitlab/backups/`
- [ ] Record the current version: `gitlab-rake gitlab:env:info | grep -i version`
- [ ] Check service status: `gitlab-ctl status`
- [ ] No pending migrations: `gitlab-rake db:migrate:status | grep down | wc -l` returns 0
- [ ] More than 10 GB free: `df -h /var/opt/gitlab`

## Upgrade

- [ ] Install the intermediate version package, if required: `dnf install ./gitlab-ce-XX.XX.XX-ce.0.el9.x86_64.rpm` (RHEL) or `dpkg -i gitlab-ce_XX.XX.XX-ce.0_amd64.deb` (Ubuntu/Debian)
- [ ] Wait for database migrations to finish (log: `/var/log/gitlab/gitlab-rails/production.log`; background migrations: Admin → Monitoring → Background migrations)
- [ ] Verify the intermediate version works
- [ ] Install the target version package the same way
- [ ] Apply the configuration: `gitlab-ctl reconfigure`

## Post-Upgrade Verification

- [ ] `gitlab-ctl status` — all services running
- [ ] `gitlab-rake gitlab:check` — no critical errors
- [ ] Open the UI — GitLab loads and shows the correct version
- [ ] Push a test commit to a test repository
- [ ] Run a test CI/CD pipeline
- [ ] `docker pull harbor.internal.company.local/library/alpine:3.19` from a runner — succeeds

## Rollback

- [ ] Stop GitLab: `gitlab-ctl stop`
- [ ] Install the previous version package
- [ ] Restore the backup: `gitlab-backup restore BACKUP=<timestamp>` and restore `gitlab.rb` / `gitlab-secrets.json`
- [ ] Verify: `gitlab-ctl reconfigure && gitlab-ctl restart && gitlab-rake gitlab:check`

## Close-Out

- [ ] Update the GitLab version in the system component inventory (CM-8)
- [ ] Commit the change to the configuration repository
- [ ] Notify users that maintenance is complete
