# Send operational alerts from Geared Community

The optional [Compose overlay](../ops/monitoring/compose.alerts.yaml) runs Prometheus and Alertmanager on the Geared host. Prometheus checks Geared every 30 seconds. Alertmanager sends new alerts and recovery notices to each configured destination. It repeats active alerts every 4 hours.

Use this setup on a trusted host. The services use HTTP inside Docker. The overlay publishes no monitoring ports. Use [remote monitoring](monitoring.md) to detect a host or Docker outage.

## Configure the destinations

Run these commands once from the checkout. Use a new private directory outside the checkout. If you already use a metrics token, copy it into `geared.token` instead of generating one.

```sh
export GEARED_ALERTS_DIR="$HOME/.geared-alerts"
mkdir -m 700 "$GEARED_ALERTS_DIR"
mkdir -m 755 "$GEARED_ALERTS_DIR/receiver"
openssl rand -hex 32 > "$GEARED_ALERTS_DIR/geared.token"
cp ops/monitoring/alertmanager.example.yml "$GEARED_ALERTS_DIR/receiver/alertmanager.yml"
```

Edit the private copy of `alertmanager.yml`. Delete each unused configuration block. Keep at least one destination. Put each secret on one line in the specified file under `receiver/`.

| Block | Configuration | Secret file |
| --- | --- | --- |
| `email_configs` | Set the sender, recipient, SMTP server, port and username. Use a server that supports STARTTLS. | Put the SMTP password in `smtp.password`. |
| `slack_configs` | Select the channel when you create the Slack incoming webhook. Set the same channel in the configuration. | Put the Slack webhook URL in `slack.url`. |
| `webhook_configs` | Use an HTTPS endpoint that accepts Alertmanager JSON by POST and returns a 2xx response. | Put the full destination URL in `webhook.url`. |

The containers run as an unprivileged user. Give that user read access to the files. On Linux, keep the parent directory private and allow reads inside it.

```sh
chmod 700 "$GEARED_ALERTS_DIR"
chmod 755 "$GEARED_ALERTS_DIR/receiver"
chmod 644 "$GEARED_ALERTS_DIR/geared.token" "$GEARED_ALERTS_DIR"/receiver/*
```

## Start monitoring

Use the same Compose project and files as the running installation. Add the alerts overlay last. The commands below use the checkout build. Omit `-f compose.override.yaml` for a published image.

```sh
export GEARED_ALERTS_DIR="$HOME/.geared-alerts"
export GEARED_METRICS_TOKEN="$(cat "$GEARED_ALERTS_DIR/geared.token")"
alerts_compose() {
  docker compose -f compose.yaml -f compose.override.yaml -f ops/monitoring/compose.alerts.yaml "$@"
}
alerts_compose run --rm --no-deps --entrypoint /bin/amtool alertmanager check-config /etc/alertmanager/alertmanager.yml
alerts_compose up -d
```

Keep both variables and the same Compose files for future updates. Geared reads the token from its environment. Prometheus reads the matching file. Recreate both services after token rotation. Restart Alertmanager after receiver changes.

## Check the installation

Run `scripts/test/alerts.sh` to check the example, the rules and the route without sending notifications. The script uses Docker Compose and OpenSSL.

After one minute, check the active target and receiver. The target should report `"health":"up"`. The receiver list should include `http://alertmanager:9093/api/v2/alerts`.

```sh
alerts_compose exec -T prometheus wget -qO- http://localhost:9090/api/v1/targets
alerts_compose exec -T prometheus wget -qO- http://localhost:9090/api/v1/alertmanagers
alerts_compose logs --since 10m prometheus alertmanager
```

These checks do not confirm delivery. For a delivery test, use a separate installation with approved test destinations. Stop only the Geared service for 4 minutes. Check each destination for `GearedUnavailable`. Start Geared again. Check for a recovery notice after the next 5-minute group interval.

See [the monitoring guide](monitoring.md) for each alert and its limits. The overlay checks readiness, ingestion failures, request rejections, disk space, maintenance failures and local backup age. The seventh rule needs a separate `geared-backup` scrape job for off-site copies.
