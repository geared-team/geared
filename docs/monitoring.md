# Monitor Geared

Use the [optional alert services](alerts.md) to send email, Slack or webhook notifications from Compose.

Use Settings > System health for recent job results. Geared removes results older than 30 days during retention runs. Job history excludes arguments and error messages.

## Configure Prometheus

1. Generate a separate random credential with `openssl rand -hex 32`.
2. Store it in the server secret store as `GEARED_METRICS_TOKEN`. Compose reads this variable when it creates the container.
3. Put the same value in a private file that Prometheus can read.
4. Restrict access to the application host and use HTTPS.
5. Copy [the alert rules](../ops/monitoring/geared.rules.yml) to the Prometheus server.
6. Merge these entries into the Prometheus configuration. Replace the sample host and paths.

```yaml
rule_files:
  - /etc/prometheus/geared.rules.yml
scrape_configs:
  - job_name: geared
    scheme: https
    authorization:
      credentials_file: /etc/prometheus/geared.token
    static_configs:
      - targets: [app.example.org]
```

Use the application address for GET /metrics. The ingestion address accepts only telemetry. The endpoint returns 404 without a token of at least 32 bytes. Invalid credentials return 401 when the endpoint is active.

Run `promtool test rules ops/monitoring/geared.test.yml` in the checkout. Configure Alertmanager and test the receiver separately. These rules do not send messages directly.

## Investigate an alert

- For an unavailable server, check the scrape credentials and /readyz. Run [the diagnostic commands](diagnostics.md).
- For ingestion errors, check the server logs and the database. For rejections, check credentials, request limits and client versions. Counters reset on restart. An idle client does not cause an alert.
- For maintenance failures, check the named task and its last result. A later run can replace a failure between scrapes.
- For low space, check the application volume. The estimate uses up to seven days of free space readings and needs at least one day of growth. Monitor PostgreSQL storage separately.
- For local backups, check the archive directory. The rule checks file age after the first visible archive. It cannot detect an empty directory or verify recovery.

## Monitor daily off-site copies

Set `GEARED_BACKUP_METRICS_FILE` to a writable file such as `/var/lib/node_exporter/textfile_collector/geared.prom` on the backup host. Enable the node exporter textfile collector for that directory. Scrape the exporter under the job name `geared-backup`.

The [backup job](offsite-backups.md) replaces the timestamp file only after it compares and renames the encrypted copy. The rule checks for a missing timestamp or a copy older than 26 hours. Monitor the exporter target separately. Adjust both backup thresholds for other schedules. Test a restore regularly.
