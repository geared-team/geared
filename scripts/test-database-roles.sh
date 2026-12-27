#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
image=${1:?Specify the local Geared image}
project=geared-roles-$(openssl rand -hex 8)
root=$(mktemp -d)
cat > "$root/test.yaml" <<'YAML'
services:
  geared:
    ports: !reset []
networks:
  default:
    internal: true
YAML
compose() {
  env -i HOME="$HOME" PATH="$PATH" GEARED_IMAGE="$image" docker compose --env-file /dev/null \
    -p "$project" -f compose.yaml -f "$root/test.yaml" "$@"
}
cleanup() {
  compose down -v --remove-orphans
  rm -rf "$root"
}
trap cleanup EXIT

# Start with the original password and an existing database without a password file.
compose run -d --name "$project-old" --entrypoint docker-entrypoint.sh \
  -e POSTGRES_PASSWORD_FILE= -e POSTGRES_PASSWORD=geared db postgres
for i in {1..60}; do
  if docker exec "$project-old" pg_isready -h 127.0.0.1 -U geared >/dev/null; then break; fi
  sleep 1
done
docker exec "$project-old" psql -U geared -c 'CREATE TABLE existing AS SELECT 27 AS value'
docker stop "$project-old"
docker rm "$project-old"
compose up -d --wait --wait-timeout 180
compose exec -T geared bin/geared rpc '[["geared_runtime"]] = Geared.Repo.query!("SELECT current_user").rows'
compose exec -T geared bin/geared-server upgrade check
compose exec -T geared bin/geared-server backup
compose exec -T geared sh -ec '
  test ! -e /run/geared-db/password
  export PGPASSWORD="$(cat "$GEARED_DB_PASSWORD_FILE")"
  if PGPASSWORD=geared psql -h db -U geared -c "SELECT 1" 2>/dev/null; then exit 1; fi
  if psql -h db -U geared -c "SELECT 1" 2>/dev/null; then exit 1; fi
  export PGUSER=geared_runtime PGHOST=db PGDATABASE=geared
  test "$(psql -XAtc "SELECT value FROM existing")" = 27
  psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO existing VALUES (1); UPDATE existing SET value=2 WHERE value=1; DELETE FROM existing WHERE value=2"
  for sql in "SET ROLE geared" "CREATE TABLE t(i int)" "CREATE TEMP TABLE t(i int)" \
    "TRUNCATE existing" "DELETE FROM schema_migrations" "ALTER TABLE existing ADD COLUMN n int"; do
    if error=$(psql -X -v VERBOSITY=verbose -c "$sql" 2>&1); then exit 1; fi
    echo "$error" | grep -F 42501
  done
'
compose exec -T db psql -U geared -c 'GRANT pg_read_server_files TO geared_runtime'
if compose run --no-deps --rm -T migrate >"$root/log" 2>&1; then exit 1; fi
grep -F 'geared_runtime has elevated privileges' "$root/log"

# Restore into empty volumes, then apply the runtime grants to the restored tables.
compose exec -T geared sh -ec 'cat /var/lib/geared/backups/*.tar.gz' > "$root/archive"
compose down -v
compose up -d --wait db
compose run --rm --no-deps -T migrate bin/geared-server restore - < "$root/archive"
compose run --rm --no-deps -T migrate
test "$(compose exec -T db psql -U geared -XAtc "SELECT tableowner FROM pg_tables WHERE tablename='existing'")" = geared
test "$(compose exec -T db psql -U geared_runtime -d geared -XAtc 'SELECT value FROM existing')" = 27
echo 'The runtime role preserved the data through upgrade, backup and restore.'
