#!/usr/bin/env bash
set -euo pipefail
umask 077

archive=${1:?Specify an encrypted backup}
identity=${2:?Specify the age identity file}
release=${3:?Specify a local Geared release directory}
work=$(mktemp -d)
cleanup() {
  if [[ -f "$work/db/postmaster.pid" ]]; then
    pg_ctl -D "$work/db" -m immediate stop >/dev/null || return 1
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Finish authentication before Geared can read any of the archive.
age -d -i "$identity" -o "$work/archive" "$archive"
openssl rand -hex 32 > "$work/password"
initdb -D "$work/db" -U geared -A scram-sha-256 --pwfile="$work/password" >/dev/null
port=$((49152 + RANDOM % 16384))
pg_ctl -D "$work/db" -l "$work/log" -o "-h 127.0.0.1 -p $port -k ''" -w start >/dev/null
export PGPASSWORD
PGPASSWORD=$(cat "$work/password")
export DATABASE_URL="postgresql://geared:$PGPASSWORD@127.0.0.1:$port/postgres"
export GEARED_DATA_DIR="$work/data"
mkdir "$GEARED_DATA_DIR"
"$release/bin/geared-server" restore "$work/archive"
psql -X -h 127.0.0.1 -p "$port" -U geared -d postgres -v ON_ERROR_STOP=1 \
  -c 'SELECT count(*) AS migrations FROM schema_migrations'

if [[ -n ${GEARED_RESTORE_METRICS_FILE:-} ]]; then
  report=$(mktemp "$GEARED_RESTORE_METRICS_FILE.XXXXXXXX")
  printf 'geared_restore_test_timestamp_seconds %s\n' "$(date +%s)" > "$report"
  chmod 644 "$report"
  mv -- "$report" "$GEARED_RESTORE_METRICS_FILE"
fi
