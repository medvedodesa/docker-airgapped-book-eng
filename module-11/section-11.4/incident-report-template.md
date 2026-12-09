# Post-Incident Review: [Short incident title]

**Incident date:** YYYY-MM-DD  
**Severity:** P1 / P2  
**Status:** Closed  
**Review author:** [Name]  
**Review date:** YYYY-MM-DD (within 5 business days of resolution)  
**ISSO notified:** Yes / No — [date, if applicable]  

---

## Summary

[2–3 sentences: what happened, how it affected users/systems, how it was resolved.]

---

## Timeline

| Time (UTC) | Event |
|------------|-------|
| HH:MM | Incident detected [source: Alertmanager / user report / on-call engineer] |
| HH:MM | [Action] |
| HH:MM | [Action] |
| HH:MM | Service restored |
| HH:MM | Incident closed |

**Time from detection to resolution:** X minutes  
**User-facing degradation:** X minutes  

---

## Impact

- **Affected systems:** [Harbor / Vault / GitLab / specific service]
- **Affected users:** [N users / N teams / everyone]
- **Data loss:** None / [description]
- **SLA breach:** No / Yes ([description])
- **Security impact:** None / [description — if yes, follow the incident reporting procedure for your authorization boundary]

---

## Root Cause

[The specific technical cause. Not "an error occurred", but "X grew to Y, which caused Z".]

---

## Contributing Factors

1. [Technical factor: missing monitoring, incorrect configuration, ...]
2. [Process factor: no runbook, no rotation, ...]
3. [...]

---

## What Helped Recovery

1. [What worked well]
2. [...]

---

## What Slowed Recovery

1. [What did not work or slowed things down]
2. [...]

---

## Follow-Up Actions

| # | Action | Owner | Due date | Status |
|---|--------|-------|----------|--------|
| 1 | [Specific action that removes the cause] | [Name] | YYYY-MM-DD | Open |
| 2 | [Add monitoring / alerting for ...] | [Name] | YYYY-MM-DD | Open |
| 3 | [Update runbook: add step ...] | [Name] | YYYY-MM-DD | Open |

Every action needs a named owner and a specific date. Track actions in the issue tracker until closed.

---

## References

- Logs: [link to Grafana Loki / SIEM query]
- Metrics: [link to the Grafana dashboard for the incident window]
- Tracker issue: [link]
- Configuration change: [link to commit / merge request]

---

*This review is blameless. Incidents come from systemic factors, and we fix them together.*

*Retain this document for the duration of the ATO review cycle (C-11.4-2).*
