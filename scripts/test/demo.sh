#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."

export DATABASE_URL=ecto://private.invalid/production
export GEARED_DATABASE_URL="$DATABASE_URL" GEARED_MIGRATION_DATABASE_URL="$DATABASE_URL"
export GEARED_GITHUB_TOKEN=private.invalid SECRET_KEY_BASE=private.invalid SMTP_HOST=private.invalid

config=$(docker compose --env-file /dev/null -p geared-demo-test -f ops/demo/compose.demo.yaml config --format json)
printf '%s\n' "$config" | jq -e '
  (tostring | contains("private.invalid") | not) and
  (.services.demo.environment.DATABASE_URL == "ecto://demo:demo@demo-db/geared_demo") and
  (.services["demo-db"].tmpfs | index("/var/lib/postgresql/data") != null) and
  all(.services[]; (.volumes // []) == []) and
  (.networks.private.internal and (.networks.private.external | not)) and
  all(.services.demo, .services["demo-db"]; (.networks | keys) == ["private"]) and
  ([.services[].ports[]?.host_ip] == ["127.0.0.1"])
'
