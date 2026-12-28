#!/usr/bin/env bash
# Requires local geared:local and postgres:17 images, Docker Compose v2, jq and OpenSSL.
set -euo pipefail
cd "$(dirname "$0")/../.."
image=${GEARED_IMAGE:-geared:local}
project=geared-isolated-$(openssl rand -hex 8)
root=$(mktemp -d)
client_volume=

# Ignore host Docker credentials, proxy settings, application variables and .env.
engine() {
  env -i HOME="$root" PATH="$PATH" docker "$@"
}
compose() {
  env -i HOME="$root" PATH="$PATH" GEARED_IMAGE="$image" GEARED_GITHUB_SYNC=off \
    docker compose --env-file /dev/null -p "$project" -f compose.yaml -f "$root/test.yaml" "$@"
}
cleanup() {
  if [[ -n $client_volume ]]; then engine volume rm "$client_volume" >/dev/null; fi
  compose down -v --remove-orphans
  find "$root" -depth -delete
}
trap cleanup EXIT
trap 'echo "Installation check failed at line $LINENO." >&2' ERR

if [[ -x /Applications/Docker.app/Contents/Resources/cli-plugins/docker-compose ]]; then
  mkdir -p "$root/.docker/cli-plugins"
  ln -s /Applications/Docker.app/Contents/Resources/cli-plugins/docker-compose "$root/.docker/cli-plugins/"
fi
cat > "$root/test.yaml" <<'YAML'
services:
  caddy:
    profiles: [disabled]
  db:
    healthcheck:
      interval: 2s
  geared:
    healthcheck:
      interval: 2s
    ports: !reset []
networks:
  default:
    internal: true
YAML

engine image inspect "$image" postgres:17 >/dev/null
compose config --format json | jq -e '
  (.networks.default.internal == true) and
  all(.services[]; (.networks | keys) == ["default"] and (.ports // []) == [])
' >/dev/null
compose up --no-build --pull never -d --wait --wait-timeout 180
server=$(compose ps -q geared)
test "$(engine network inspect "${project}_default" --format '{{.Internal}}')" = true
compose exec -T geared bin/geared-server doctor --json | jq -e '.ready' >/dev/null
echo 'The new Community server is ready on an internal network with no published ports.'

# Submit the real setup form and check that the one-time link stops working.
compose exec -T geared sh -eu <<'SH'
url=http://127.0.0.1:4000
setup=$(bin/setup | sed -n 's|^http://[^/]*/first-admin/|/first-admin/|p')
test -n "$setup"
curl -fsS -c /tmp/admin.cookies "$url$setup" > /tmp/setup.html
csrf=$(sed -n 's/.*name="_csrf_token"[^>]*value="\([^"]*\)".*/\1/p' /tmp/setup.html)
test -n "$csrf"
test "$(curl -sS -b /tmp/admin.cookies -c /tmp/admin.cookies -o /dev/null -w '%{http_code}' \
  --data-urlencode "_csrf_token=$csrf" --data-urlencode 'admin[email]=admin@example.invalid' "$url$setup")" = 302
test "$(curl -sS -o /dev/null -w '%{http_code}' "$url$setup")" = 404
test "$(curl -sS -b /tmp/admin.cookies -o /dev/null -w '%{http_code}' "$url/settings/instance")" = 200
SH
echo 'The first admin signed in. The setup link now returns 404.'

# The token and installer stay on stdin and in the disposable client home.
client_volume=$(engine volume create --name "${project}_client")
client() {
  local network=$1
  shift
  engine run --rm --pull never -i --network "$network" -v "$client_volume:/tmp" \
    --workdir /tmp -e HOME=/tmp/home --entrypoint sh "$image" -ec '
      export PATH="$HOME/.local/bin:$PATH"
      exec "$@"
    ' sh "$@"
}
online="container:$server"
compose exec -T geared bin/geared rpc '
  false = Application.fetch_env!(:geared, :cloud)
  admin = Geared.Accounts.get_user_by_email("admin@example.invalid")
  true = Geared.Accounts.admin?(admin)
  {:ok, _} = Geared.Instance.save(admin, %{"timezone" => "Etc/UTC", "raw_days" => "90"})
  {:ok, token, _} = Geared.Accounts.create_own_ingest_token(Geared.Accounts.scope_for(admin), %{name: "isolated"})
  IO.puts(token)
' | awk '/^gt_[A-Za-z0-9_-]+$/ && length == 46 {token=$0; n++} END {if (n != 1) exit 1; print token}' |
  client "$online" timeout 45 sh -ec '
    mkdir -p "$HOME/.claude" "$HOME/.codex"
    curl -fsS http://127.0.0.1:4000/install.sh -o install.sh
    # The installer reads the token from its controlling terminal.
    timeout 30 script -qe -E never -c "sh install.sh --token-stdin" /dev/null >/dev/null
  '
client "$online" sh -ec 'test -s "$HOME/.local/share/geared/NOTICES.txt"'
client "$online" geared doctor --json | jq -e '.ok' >/dev/null
client "$online" geared status --json | jq -er '
  select(.server == "http://127.0.0.1:4000" and .agents["Claude Code"] and .agents.Codex and .queue.pending == 0) |
  "The local installer configured Claude Code and Codex with CLI \(.version)."
'

event_count() {
  compose exec -T db psql -XAt -U geared -c "SELECT count(*) FROM events WHERE source = 'hook'"
}
test "$(event_count)" = 0
client none sh -eu <<'SH'
for agent in claude_code codex; do
  printf '{"session_id":"isolated-%s","hook_event_name":"UserPromptSubmit","prompt":"Synthetic test input"}\n' "$agent" |
    geared hook --agent "$agent"
  printf '{"session_id":"isolated-%s","hook_event_name":"Stop"}\n' "$agent" |
    geared hook --agent "$agent"
done
SH
client none geared status --json | jq -e '.queue.pending == 4 and .queue.failed == 0' >/dev/null
test "$(event_count)" = 0
echo 'With networking disabled, four synthetic hooks remained on the client and none reached the server.'

client "$online" timeout 45 sh -ec '
  for attempt in $(seq 1 20); do
    geared sync --json >/dev/null
    if geared status --json | grep -q "\"pending\":0"; then break; fi
    sleep 1
  done
  geared status --json
' | jq -e '.queue.pending == 0 and .queue.failed == 0 and .queue.delayed == 0 and .last_delivery_at_ms != null' >/dev/null
test "$(event_count)" = 4
compose exec -T db psql -XAt -U geared -c "
  SELECT agent, kind FROM events
  WHERE source = 'hook' AND session_id = 'isolated-' || agent
    AND attributes->>'user.email' = 'admin@example.invalid'
  ORDER BY agent, kind" | diff -u <(printf '%s\n' 'claude_code|turn_end' 'claude_code|turn_start' 'codex|turn_end' 'codex|turn_start') -
echo 'The queue drained. PostgreSQL holds one turn start and end for each agent under the first admin.'
# Session pages load their data over a live socket. The CSV uses the same query over HTTP.
compose exec -T geared sh -eu <<'SH'
for attempt in $(seq 1 20); do
  curl -fsS -b /tmp/admin.cookies http://127.0.0.1:4000/export/sessions > /tmp/sessions.csv
  if grep -q 'isolated-claude_code' /tmp/sessions.csv && grep -q 'isolated-codex' /tmp/sessions.csv; then
    curl -fsS -b /tmp/admin.cookies http://127.0.0.1:4000/settings/instance/about > /tmp/about.html
    grep -q 'download-beam-cdx-json' /tmp/about.html
    curl -fsS -b /tmp/admin.cookies http://127.0.0.1:4000/settings/instance/about/beam.cdx.json > /tmp/beam.json
    cmp /tmp/beam.json /app/lib/geared-*/priv/distribution/beam.cdx.json
    echo 'The first admin can export both sessions and download the local server inventory.'
    exit 0
  fi
  sleep 1
done
echo 'The session export did not include both agents.' >&2
exit 1
SH
