#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."

image=${GEARED_REPLICA_IMAGE:-$(docker build -q --build-arg GEARED_EDITION=community .)}
a= b= db=
network=$(docker network create --internal "geared-replicas-$(openssl rand -hex 8)")
cleanup() {
  for id in "$a" "$b" "$db"; do
    if [[ -n $id ]]; then docker rm -fv "$id" >/dev/null || true; fi
  done
  docker network rm "$network" >/dev/null
}
trap cleanup EXIT
trap 'exit 130' INT TERM

wait_for() {
  local deadline=$((SECONDS + 60))
  until "$@"; do
    if (( SECONDS >= deadline )); then
      echo "Timed out waiting for $1." >&2
      return 1
    fi
    sleep 1
  done
}

db=$(docker run -d --network "$network" --network-alias store --tmpfs /var/lib/postgresql/data \
  -e POSTGRES_USER=probe -e POSTGRES_PASSWORD=probe postgres:17)
wait_for docker exec "$db" pg_isready -h 127.0.0.1 -U probe -q
settings=(--network "$network" -e DATABASE_URL=ecto://probe:probe@store/probe
  -e SECRET_KEY_BASE="$(openssl rand -hex 48)" -e GEARED_GITHUB_SYNC=off
  -e RELEASE_DISTRIBUTION=name -e RELEASE_COOKIE="$(openssl rand -hex 32)")
docker run --rm "${settings[@]}" "$image" bin/migrate >/dev/null

# The release and each RPC client need the current container IP.
node_env='export RELEASE_NODE=geared@$(hostname -i)'
start_node() {
  docker run -d "${settings[@]}" --network-alias peers -e DNS_CLUSTER_QUERY=peers \
    "$image" sh -ec "$node_env; exec bin/server"
}
rpc() {
  docker exec "$1" sh -ec "$node_env; exec bin/geared rpc \"\$1\"" sh "$2"
}
ready() {
  docker exec "$1" curl -fs --max-time 3 http://127.0.0.1:4000/readyz >/dev/null
}
joined() {
  rpc "$b" 'IO.puts(length(Node.list()))' | grep -qx 1
}
sql() {
  docker exec "$db" psql -XAt -v ON_ERROR_STOP=1 -U probe -c "$1"
}
rolled_up() {
  [[ $(sql "SELECT count(*) FROM session_days WHERE session_id = '$1' AND requests = 1") == 1 ]]
}

# Subscribe before the HTTP request. A new token isolates each receipt from other traffic.
deliver() {
  rpc "$1" "
    session = \"$2\"
    target = $3
  "'
    {:ok, token, record} = Geared.Accounts.create_ingest_token(nil, %{name: session})
    hash = record.token_hash
    :ok = Phoenix.PubSub.subscribe(Geared.PubSub, Geared.Ingest.rollout_topic(hash))
    attrs = for {key, value} <- [{"session.id", session}, {"model", "claude-sonnet-4-6"},
                                  {"input_tokens", "100"}, {"output_tokens", "20"}] do
      %{key: key, value: %{stringValue: value}}
    end
    log = %{timeUnixNano: to_string(System.system_time(:nanosecond)),
            body: %{stringValue: "claude_code.api_request"}, attributes: attrs}
    body = JSON.encode!(%{resourceLogs: [%{scopeLogs: [%{logRecords: [log]}]}]})
    args = ["-fsS", "--max-time", "10", "-H", "Content-Type: application/json",
            "-H", "Authorization: Bearer " <> token, "-d", body, "http://127.0.0.1:4000/v1/logs"]
    {"{}", 0} = :erpc.call(target, System, :cmd, ["curl", args], 15_000)
    receive do
      {:rollout, ^hash, "logs", _} -> :ok
    after
      5_000 -> raise "No rollout receipt"
    end
    %{rows: [[1]]} = Geared.Repo.query!("SELECT count(*) FROM events WHERE session_id = $1", [session])
    IO.puts("#{session}: HTTP on #{target}, receipt and committed event on #{node()}")
  '
}

echo "Starting two Community replicas from $image."
a=$(start_node)
b=$(start_node)
wait_for ready "$a"
wait_for ready "$b"
wait_for joined
rpc "$a" '
  false = Code.ensure_loaded?(GearedCloud)
  [peer] = Node.list()
  token = Phoenix.Token.sign(GearedWeb.Endpoint, "probe", :shared)
  {:ok, :shared} = :erpc.call(peer, Phoenix.Token, :verify, [GearedWeb.Endpoint, "probe", token, [max_age: 60]])
  IO.puts("B verified a Phoenix token signed on A.")
  for _ <- 1..30, do: true = GearedWeb.LoginLimit.allow?(:preview, :probe)
  false = GearedWeb.LoginLimit.allow?(:preview, :probe)
  true = :erpc.call(peer, GearedWeb.LoginLimit, :allow?, [:preview, :probe])
  IO.puts("A blocked attempt 31. B still accepted the same login key.")

  parent = self()
  {:ok, _} = Task.Supervisor.start_child(Geared.TaskSupervisor, fn ->
    Geared.Operations.exclusive(Geared.Retention, fn ->
      Geared.Repo.transaction(fn ->
        Geared.Repo.query!("SELECT pg_advisory_xact_lock(4242001)")
        send(parent, :locked)
        receive do
          :release -> :ok
        after
          120_000 -> raise "Lock holder timed out"
        end
      end, timeout: :infinity)
    end)
  end)
  receive do
    :locked -> IO.puts("A holds both locks.")
  after
    10_000 -> raise "Could not acquire both locks"
  end
'
deliver "$b" before 'hd(Node.list())'
rpc "$b" '
  :busy = Geared.Operations.exclusive(Geared.Retention, fn -> :unexpected end)
  0 = Geared.Rollups.run()
  IO.puts("B deferred both jobs.")
'
[[ $(sql "SELECT count(*) FROM rollup_queue WHERE session_id = 'before'") -gt 0 ]]
[[ $(sql "SELECT count(*) FROM session_days") == 0 ]]

echo "Killing A with committed work still in the queue."
docker kill "$a" >/dev/null
wait_for rolled_up before
ready "$b"
rpc "$b" '
  [] = Node.list()
  :acquired = Geared.Operations.exclusive(Geared.Retention, fn -> :acquired end)
  IO.puts("B processed the queue and acquired the retention lock.")
'
deliver "$b" surviving 'node()'
wait_for rolled_up surviving
docker start "$a" >/dev/null
wait_for ready "$a"
wait_for joined
deliver "$a" rejoined 'hd(Node.list())'
wait_for rolled_up rejoined
[[ $(sql 'SELECT count(*) FROM events') == 3 ]]
[[ $(sql 'SELECT count(*), sum(requests) FROM session_days') == '3|3' ]]
echo "PASS: 3 events, 3 session days and 3 requests after recovery."
