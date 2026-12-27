#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d /tmp/geared-capacity.XXXXXXXX)
cleanup() {
  if [[ -f "$root/db/postmaster.pid" ]]; then
    pg_ctl -D "$root/db" -m fast -w stop || return
  fi
  rm -rf "$root"
}
trap cleanup EXIT
unset PGHOST PGHOSTADDR PGSERVICE PGPORT PGUSER PGDATABASE PGOPTIONS
nice -n 10 initdb -D "$root/db" -U capacity -A trust -E UTF8 --locale=C >/dev/null
nice -n 10 pg_ctl -D "$root/db" -l "$root/log" -o "-h '' -k $root -c max_parallel_workers=0" -w start
export MIX_ENV=test MIX_TEST_PARTITION=bench28 ERL_FLAGS="+S 2:2" GEARED_TIMEZONE=UTC
for people in 5 20 100 500; do
  createdb -h "$root" -U capacity "capacity_$people"
  nice -n 10 unbuffer mix run --no-start scripts/capacity.exs "$root" "$people"
done
