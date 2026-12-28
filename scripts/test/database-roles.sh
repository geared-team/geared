#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/../.."
image=${1:?Specify the local Geared image}
project=geared-roles-$(openssl rand -hex 8)
root=$(mktemp -d)
cat > "$root/test.yaml" <<'YAML'
services:
  caddy:
    profiles: [disabled]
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
compose exec -T geared bin/geared rpc '%{client_tls: true, backend_tls: "TLS" <> _} = Geared.Operations.database_security()'
# Force the next daily check to encounter a short-lived certificate.
compose exec -T db sh -eu <<'SH'
dir=/run/geared-tls
ca=/run/geared-trust/ca.crt
started=$(psql -U geared -XAtc 'SELECT pg_postmaster_start_time()')
fingerprint() {
  openssl s_client -connect 127.0.0.1:5432 -starttls postgres -CAfile "$ca" -verify_hostname db -verify_return_error </dev/null 2>/dev/null |
    openssl x509 -noout -fingerprint -sha256
}
before=$(fingerprint)
openssl req -new -x509 -days 1 -key "$dir/current/server.key" -subj /CN=db -addext subjectAltName=DNS:db \
  -CA "$ca" -CAkey /run/geared-ca/ca.key -out "$dir/current/server.crt"
touch -d '2 days ago' "$dir/checked"
for attempt in $(seq 1 25); do
  if [ "$(fingerprint)" != "$before" ]; then break; fi
  sleep 1
done
test "$(fingerprint)" != "$before"
test "$(fingerprint)" = "$(openssl x509 -in "$dir/current/server.crt" -noout -fingerprint -sha256)"
openssl x509 -in "$dir/current/server.crt" -noout -checkend 2592000
test "$started" = "$(psql -U geared -XAtc 'SELECT pg_postmaster_start_time()')"
echo 'PostgreSQL serves the renewed certificate without a restart.'
SH
compose exec -T geared bin/geared-server upgrade check
compose exec -T geared bin/geared-server backup
compose exec -T geared sh -ec '
  test ! -e /run/geared-db/password
  test ! -e /run/geared-ca/ca.key
  test ! -e /run/geared-tls/current/server.key
  export PGPASSWORD="$(cat "$GEARED_DB_PASSWORD_FILE")"
  export PGSSLMODE=verify-full PGSSLROOTCERT=/run/geared-trust/ca.crt
  if error=$(PGSSLMODE=disable psql -h db -U geared_runtime -d geared -c "SELECT 1" 2>&1); then exit 1; fi
  echo "$error" | grep -F "no encryption"
  if error=$(PGSSLROOTCERT=/etc/ssl/certs/ca-certificates.crt psql -h db -U geared_runtime -d geared -c "SELECT 1" 2>&1); then exit 1; fi
  echo "$error" | grep -i "certificate verify failed"
  if PGPASSWORD=geared psql -h db -U geared -c "SELECT 1" 2>/dev/null; then exit 1; fi
  if psql -h db -U geared -c "SELECT 1" 2>/dev/null; then exit 1; fi
  export PGUSER=geared_runtime PGHOST=db PGDATABASE=geared
  test "$(psql -XAtc "SELECT value FROM existing")" = 27
  psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO existing VALUES (1); UPDATE existing SET value=2 WHERE value=1; DELETE FROM existing WHERE value=2"
  psql -X -v ON_ERROR_STOP=1 -c "BEGIN; INSERT INTO geared_demo.teams (name, inserted_at, updated_at) VALUES (current_user, now(), now()); SELECT geared_demo.reset_data(); ROLLBACK"
  for sql in "SET ROLE geared" "CREATE TABLE t(i int)" "CREATE TEMP TABLE t(i int)" \
    "CREATE TABLE geared_demo.t(i int)" "ALTER TABLE geared_demo.teams ADD COLUMN n int" \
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
