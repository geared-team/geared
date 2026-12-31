#!/usr/bin/env bash
set -euo pipefail

previous=${1:?Specify the verified release directory}
candidate=${2:?Specify the current bundle directory}
project=geared-upgrade-$(openssl rand -hex 8)
root=$(mktemp -d)
bundle=$previous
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
  env -i HOME="$HOME" PATH="$PATH" docker compose --env-file /dev/null -p "$project" \
    -f "$bundle/compose.yaml" -f "$root/test.yaml" "$@"
}
cleanup() {
  compose down -v --remove-orphans
  rm -rf "$root"
}
trap cleanup EXIT

sql() {
  compose exec -T db psql -XAt -v ON_ERROR_STOP=1 -U geared -c "$1"
}
rpc() {
  compose exec -T geared bin/geared rpc "$1"
}
start() {
  compose up -d --no-build --pull never --wait --wait-timeout 180
  compose exec -T geared bin/geared-server upgrade check
  sql "SELECT count(*) || ' applied migrations' FROM public.schema_migrations"
}
hook() {
  printf 'Authorization: Bearer %s\n' "$token" |
    compose exec -T geared curl -fsS -o /dev/null -H @- -H 'Content-Type: application/json' \
      -H 'x-geared-agent: claude_code' -d '{"session_id":"upgrade-'"$1"'","hook_event_name":"Stop"}' \
      http://127.0.0.1:4000/v1/hooks
}
snapshot() {
  sql "SELECT to_jsonb(e) FROM public.events e ORDER BY 1;
       SELECT session_id FROM public.session_facts ORDER BY 1;
       SELECT user_id, sha256(token) FROM public.users_tokens WHERE context = 'session';"
  compose exec -T geared sha256sum /var/lib/geared/secret_key_base
}
check_counts() {
  test "$(sql 'SELECT count(*) FROM public.events')" = "$1"
  test "$(sql 'SELECT count(DISTINCT session_id) FROM public.session_facts')" = "$1"
}

compose config --format json | jq -e '.services | .geared.image == .migrate.image and
  (.geared.image | test("^ghcr[.]io/geared-team/geared@sha256:[a-f0-9]{64}$"))' >/dev/null
start
token=$(rpc '
  alias Geared.Accounts
  {:ok, admin} = Accounts.create_first_admin("upgrade@example.invalid")
  Accounts.generate_user_session_token(admin)
  {:ok, token, _} = Accounts.create_ingest_token(admin, %{name: "upgrade"})
  IO.puts(token)' | awk '/^gt_[A-Za-z0-9_-]+$/ {print}')
[[ $token =~ ^gt_[A-Za-z0-9_-]{43}$ ]]
for n in 1 2 3 4; do hook "$n"; done
check_counts 4
snapshot > "$root/before"
compose down

bundle=$candidate
start
snapshot > "$root/after"
cmp "$root/before" "$root/after"
rpc '
  alias Geared.Accounts
  [[token]] = Geared.Repo.query!("SELECT token FROM users_tokens WHERE context = \x27session\x27").rows
  {%{email: "upgrade@example.invalid"} = admin, _} = Accounts.get_user_by_session_token(token)
  true = Accounts.admin?(admin)'
hook 5
check_counts 5
echo "The upgrade preserved four events, session IDs, the key and administrator access. The original token added a fifth session."
