#!/usr/bin/env bash
# Checks the three review environments and prints the ids the personas need.
# usage: .agents/skills/persona-review/scripts/environments.sh
#
# Each environment is a Geared server on its own port and database:
#   solo   4000  geared_dev         1 person, no GitHub token (a new install)
#   mid    4001  geared_demo        21 people, 4 teams (demo seeds)
#   large  4002  geared_viz_scale   about 100 people, 8 teams, about 1M events in 30 days
# Override with SOLO_DB, MID_DB, LARGE_DB.
set -u
cd "$(git rev-parse --show-toplevel)"

latest=$(ls priv/repo/migrations | tail -1 | cut -d_ -f1)

check() {
  local name=$1 port=$2 db=$3 token=$4
  echo "== $name: port $port, database $db"
  if ! psql -tA -d "$db" -c "select 1" >/dev/null 2>&1; then
    echo "   MISSING database. Create it (see SKILL.md, Environments)."
    return
  fi
  local version
  version=$(psql -tA -d "$db" -c "select max(version) from schema_migrations")
  if [ "$version" != "$latest" ]; then
    echo "   NOT MIGRATED: at $version, code needs $latest. Run: GEARED_DEV_DB=$db mix ecto.migrate"
  fi
  if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "   server: running"
  else
    echo "   server: not running. Start it in the background with:"
    echo "   GEARED_DEV_DB=$db ${token}PORT=$port GEARED_TIMEZONE=America/Sao_Paulo mix phx.server"
  fi
  local people sessions events
  people=$(psql -tA -d "$db" -c "select count(distinct attributes->>'user.email') from events where time > now() - interval '30 days'")
  events=$(psql -tA -d "$db" -c "select count(*) from events where time > now() - interval '30 days'")
  echo "   last 30 days: $people people, $events events"
  echo "   person: $(psql -tA -d "$db" -c "select attributes->>'user.email' from events where kind = 'request' and time > now() - interval '30 days' and attributes->>'user.email' is not null group by 1 order by count(*) desc limit 1")"
  echo "   session: $(psql -tA -d "$db" -c "select session_id from events where kind = 'request' and time > now() - interval '14 days' group by 1 order by count(*) desc limit 1")"
  echo "   changes: $(psql -tA -d "$db" -c "select coalesce(string_agg(id || ' ' || title, ' | ' order by id), 'none') from annotations")"
}

# The mid and large servers get a placeholder GitHub token, or Leverage stays
# blank, and GEARED_GITHUB_SYNC=off, so the hourly sync does not call GitHub
# with it. The solo server has no token on purpose: it plays a new install.
check solo 4000 "${SOLO_DB:-geared_dev}" ""
check mid 4001 "${MID_DB:-geared_demo}" "GEARED_GITHUB_TOKEN=synthetic-not-used GEARED_GITHUB_SYNC=off "
check large 4002 "${LARGE_DB:-geared_viz_scale}" "GEARED_GITHUB_TOKEN=synthetic-not-used GEARED_GITHUB_SYNC=off "
