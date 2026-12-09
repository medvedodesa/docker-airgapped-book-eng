# LogQL: Practical Queries for Air-Gapped Docker Infrastructure

A collection of LogQL queries for day-to-day work in Grafana Explore and for building alert rules.
The queries are written for Loki 3.x with Promtail (or Fluent Bit) collecting Docker container logs; adjust label names to match your collector configuration.

---

## Basic Filters

### All logs of a specific container
```
{container_name="harbor-core"}
```

### Logs by image name
```
{image_name=~"prom/.*"}
```

### All logs from all hosts for the last hour
```
{job=~".+"}
```

### Logs from a specific host only
```
{hostname="server01.internal.company.local"}
```

---

## Content Filtering

### Errors only (case-insensitive)
```
{container_name=~".+"} |= "error" or "ERROR" or "Error"
```

### Exclude noisy healthcheck lines
```
{container_name="nginx"} != "GET /health" != "200"
```

### Regular expression: HTTP 5xx responses
```
{container_name=~"api|backend"} |~ `HTTP/[12]\.[01]" 5\d\d`
```

### Java stack trace lines only
```
{container_name=~".+"} |~ "Exception|Error" |~ "at com\\.company"
```

---

## Parsing Structured Logs

### JSON logs: filter by level
```
{container_name="api"} | json | level="error"
```

### JSON logs: specific error code
```
{container_name="api"} | json | error_code="DB_CONNECTION_FAILED"
```

### Logfmt: field extraction
```
{container_name="vault"} | logfmt | operation="read" | path=~"secret/prod/.*"
```

### Nginx access log: slow requests (>1s)
```
{container_name="nginx"} 
  | regexp `(?P<method>\w+) (?P<path>[^ ]+) [^ ]+ (?P<status>\d+) \d+ (?P<duration>[0-9.]+)`
  | duration > 1s
```

---

## Metrics from Logs (LogQL Metric Queries)

### Error rate by container
```
sum by (container_name) (
  rate({job="docker"}[5m] |= "error")
)
```

### Number of HTTP 5xx responses over a period
```
sum(count_over_time({container_name="nginx"} |~ "\" 5\d\d "[5m]))
```

### Top 5 containers by log volume
```
topk(5,
  sum by (container_name) (
    rate({job="docker"}[10m])
  )
)
```

### Log write rate (bytes/sec)
```
sum by (hostname) (
  bytes_rate({job="docker"}[5m])
)
```

---

## Security Audit

### All Vault audit events
```
{job="vault"} | json | type="request"
```

### Failed Vault authentications
```
{job="vault"} | json | type="response" | error != ""
```

### Access to production secrets
```
{job="vault"} | json | path=~"secret/prod/.*" | type="request"
```

### Suspicious exec in containers (Falco)
```
{job="falco"} |= "exec_in_container" | json | priority="WARNING" or priority="CRITICAL"
```

### GitLab CI configuration changes
```
{job="gitlab"} |= "audit" |= "pipeline" |= "variable"
```

### Failed Harbor logins
```
{container_name="harbor-core"} |= "401" |= "Unauthorized"
```

---

## Incident Response

### All events around an incident (±5 minutes from time T)
```
{job=~".+"} 
  | line_format "{{.container_name}}: {{.line}}"
```
In Grafana, set the time range to the incident moment ±5 minutes.

### Logs of a specific service on OOM kill
```
{container_name="api"} |= "killed" or "OOMKilled" or "out of memory"
```

### Last 100 lines after a container failure
```
{container_name="harbor-db"} |= "FATAL" or "panic" or "Segmentation fault"
```

### Correlation: Prometheus metrics + Loki logs
In Grafana, use the Mixed data source:
- Panel 1: `rate(container_cpu_usage_seconds_total{name="api"}[5m])` → Prometheus
- Panel 2: `{container_name="api"} | json | level="error"` → Loki
- Linked time range for correlation

---

## Operational Monitoring

### GitLab pipeline errors over the last 24 hours
```
count_over_time({job="gitlab-runner"} |= "ERROR" [24h])
```

### Harbor: replication errors
```
{container_name="harbor-jobservice"} |= "replication" |= "failed" or "error"
```

### Expiring certificates (from application logs)
```
{job="docker"} |= "certificate" |= "expire" or "expir"
```

### Slow Vault requests (from the audit log)
```
{job="vault"} | json | type="response" | duration > 500
```

---

## LogQL-Based Alerts

Add to Grafana Alerting (Loki data source):

### Critical errors in production (>5 in 5 min)
```
sum(count_over_time({container_name=~"api|backend"} |= "CRITICAL" [5m])) > 5
```

### Falco: container escape attempt
```
count_over_time({job="falco"} |= "container_escape" [1m]) > 0
```

### Vault audit: secret access outside business hours
```
count_over_time({job="vault"} | json | path=~"secret/prod/.*" [1m]) > 0
```

---

## Useful Loki API Commands

```bash
# Last 50 lines of a container
curl -G "http://loki.internal:3100/loki/api/v1/query_range" \
  --data-urlencode 'query={container_name="api"}' \
  --data-urlencode 'limit=50' \
  --data-urlencode "start=$(date -d '5 minutes ago' +%s)000000000" \
  --data-urlencode "end=$(date +%s)000000000" | python3 -m json.tool

# Log volume over the last 24 hours
curl -G "http://loki.internal:3100/loki/api/v1/query" \
  --data-urlencode 'query=sum(bytes_over_time({job="docker"}[24h]))' | python3 -m json.tool

# List active log streams
curl -G "http://loki.internal:3100/loki/api/v1/labels" | python3 -m json.tool
```
