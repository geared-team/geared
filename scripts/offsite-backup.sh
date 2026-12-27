#!/usr/bin/env bash
set -euo pipefail
umask 077

destination=${1:?Specify an existing off-site directory}
recipients=${2:?Specify the age recipients file}
source=${3:?Specify compose, fly or a local release directory}
[[ -d "$destination" ]] || { echo "Missing backup directory" >&2; exit 1; }

work=$(mktemp -d)
partial=
cleanup() {
  rm -rf "$work"
  if [[ -n "$partial" ]]; then rm -f -- "$partial"; fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Run on the source so the archive never accumulates on the application volume.
export_archive='
set -eu
umask 077
GEARED_BACKUP_DIR=$(mktemp -d)
export GEARED_BACKUP_DIR
cleanup() { rm -rf "$GEARED_BACKUP_DIR"; }
trap cleanup EXIT
bin/geared-server backup >&2
cat "$GEARED_BACKUP_DIR"/geared-*.tar.gz
'

case "$source" in
  compose) docker compose exec -T -w /app geared sh -c "$export_archive" ;;
  fly) fly ssh console --quiet --app "${FLY_APP:?Set FLY_APP}" --user nobody \
    --command "sh -c 'cd /app || exit 1; $export_archive'" ;;
  *) (cd "$source" && sh -c "$export_archive") ;;
esac > "$work/archive"

gzip -t "$work/archive"
tar -tzf "$work/archive" manifest.json database.dump >/dev/null
age -R "$recipients" -o "$work/encrypted" "$work/archive"
name="geared-$(date -u +%Y%m%dT%H%M%SZ)-$(openssl rand -hex 8).tar.gz.age"
partial=$(mktemp "$destination/.partial.XXXXXXXX")
cat "$work/encrypted" > "$partial"
cmp "$work/encrypted" "$partial"
mv -- "$partial" "$destination/$name"
printf '%s\n' "$destination/$name"

if [[ -n ${GEARED_BACKUP_METRICS_FILE:-} ]]; then
  partial=$(mktemp "$GEARED_BACKUP_METRICS_FILE.XXXXXXXX")
  printf 'geared_offsite_backup_timestamp_seconds %s\n' "$(date +%s)" > "$partial"
  chmod 644 "$partial"
  mv -- "$partial" "$GEARED_BACKUP_METRICS_FILE"
fi
