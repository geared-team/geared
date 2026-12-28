#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

if [ -z "${GEARED_DEMO_IMAGE:-}" ]; then
  docker build -t geared:demo .
fi

project="geared-demo-$(openssl rand -hex 8)"
compose() {
  docker compose --env-file /dev/null -p "$project" -f ops/demo/compose.demo.yaml "$@"
}

trap 'compose down' EXIT
trap 'exit 130' INT TERM HUP
echo "Starting $project with synthetic data."
compose up --wait
compose exec -T demo bin/geared-server admin recover demo@example.invalid
echo "Open the private link above. Press Ctrl+C to remove the demo."
compose wait demo demo-db preview
