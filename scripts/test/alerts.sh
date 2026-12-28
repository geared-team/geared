#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."

GEARED_ALERTS_DIR=$(mktemp -d)
trap 'rm "$GEARED_ALERTS_DIR/geared.token" && rmdir "$GEARED_ALERTS_DIR"' EXIT
GEARED_METRICS_TOKEN=$(openssl rand -hex 32)
export GEARED_ALERTS_DIR GEARED_METRICS_TOKEN
printf '%s' "$GEARED_METRICS_TOKEN" > "$GEARED_ALERTS_DIR/geared.token"
chmod 644 "$GEARED_ALERTS_DIR/geared.token"

image_for() {
  docker compose -f compose.yaml -f ops/monitoring/compose.alerts.yaml config --images "$1"
}
prometheus=$(image_for prometheus)
alertmanager=$(image_for alertmanager)

promtool() {
  docker run --rm --network none --entrypoint /bin/promtool \
    -v "$PWD/ops/monitoring:/etc/prometheus:ro" \
    -v "$GEARED_ALERTS_DIR/geared.token:/run/secrets/geared.token:ro" "$prometheus" "$@"
}
amtool() {
  docker run --rm --network none --entrypoint /bin/amtool \
    -v "$PWD/ops/monitoring:/etc/alertmanager:ro" "$alertmanager" "$@"
}

promtool check config /etc/prometheus/prometheus.yml
promtool test rules /etc/prometheus/geared.test.yml
config=/etc/alertmanager/alertmanager.example.yml
amtool check-config "$config"
amtool config routes test --config.file="$config" --verify.receivers=operators alertname=GearedUnavailable job=geared
