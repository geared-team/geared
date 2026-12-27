#!/usr/bin/env bash
set -euo pipefail
image=${1:?Specify the local Geared image}
name=geared-restore-$(openssl rand -hex 8)
docker network create --internal "$name" >/dev/null
cleanup() {
  docker rm -fv "$name" >/dev/null || true
  docker volume rm "$name-source" "$name-target" >/dev/null || true
  docker network rm "$name" >/dev/null
}
trap cleanup EXIT
docker run -d --name "$name" --network "$name" --network-alias db \
  -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_USER=geared postgres:17 >/dev/null
sql() {
  docker exec "$name" psql -XAt -v ON_ERROR_STOP=1 -U geared -d "$1" -c "$2"
}
for i in {1..60}; do
  if docker exec "$name" pg_isready -U geared -h 127.0.0.1 >/dev/null; then break; fi
  sleep 1
done
sql geared 'CREATE DATABASE recovered'
source_server() {
  docker run --rm --network "$name" -v "$name-source:/var/lib/geared" \
    -e DATABASE_URL=postgresql://geared@db/geared "$image" "$@"
}
restore() {
  docker run --rm --network "$name" -v "$name-target:/var/lib/geared" -v "$name-source:/original:ro" \
    -e DATABASE_URL=postgresql://geared@db/recovered "$image" bin/geared-server restore "/original/backups/$1"
}
source_server bin/migrate >/dev/null
sql geared "INSERT INTO instance_settings (id, name, inserted_at, updated_at) VALUES (1, 'Restore check', now(), now())"
source_server bin/geared-server backup
file=$(source_server bin/geared-server backup list | awk -F/ '/^\/var\/lib\/geared\/backups\/geared-.*tar.gz$/ {print $NF}')
test -n "$file"
source_server sh -ec 'cd /var/lib/geared/backups && printf broken >bad.tar.gz'
if restore bad.tar.gz 2>/dev/null; then exit 1; fi
sql recovered 'CREATE SCHEMA occupied'
if restore "$file" 2>/dev/null; then exit 1; fi
sql recovered 'DROP SCHEMA occupied'
source_server cat "/var/lib/geared/backups/$file" |
  docker run --rm -i --network "$name" -v "$name-target:/var/lib/geared" \
    -e DATABASE_URL=postgresql://geared@db/recovered "$image" bin/geared-server restore -
test "$(sql recovered 'SELECT name FROM instance_settings')" = 'Restore check'
docker run --rm --network none -v "$name-target:/var/lib/geared:ro" -v "$name-source:/original:ro" \
  "$image" cmp /var/lib/geared/secret_key_base /original/secret_key_base
if restore "$file" 2>/dev/null; then exit 1; fi
test "$(sql recovered 'SELECT name FROM instance_settings')" = 'Restore check'
source_server sh -ec 'mv /var/lib/geared/secret_key_base /var/lib/geared/original'
if source_server bin/geared-server backup 2>/dev/null; then exit 1; fi
source_server test ! -e /var/lib/geared/secret_key_base
echo 'The restore preserved the key and data. It rejected a damaged archive and a populated database.'
