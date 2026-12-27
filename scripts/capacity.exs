alias Geared.{Repo, Rollups}
[root, people] = System.argv()
true = Mix.env() == :test
true = String.starts_with?(root, "/tmp/geared-capacity.")
true = File.exists?(Path.join(root, ".s.PGSQL.5432"))
database = "capacity_" <> people

Application.put_env(:geared, Repo,
  socket_dir: root,
  username: "capacity",
  database: database,
  pool_size: 4,
  parameters: [work_mem: "64MB"],
  prepare: :unnamed
)

Application.put_env(:geared, Geared.Ingest.Buffer, enabled: true)
{:ok, _} = Application.ensure_all_started(:geared)
Logger.configure(level: :warning)
[[^database, nil]] = Repo.query!("SELECT current_database(), inet_server_addr()").rows
Ecto.Migrator.run(Repo, :up, all: true, log: false)

Rollups.upgrade()
:done = Rollups.backfill()
Rollups.initialize_signals()

size = fn ->
  Repo.query!("SELECT pg_database_size(current_database())").rows
  |> List.flatten()
  |> List.first()
end

base = size.()
IO.inspect({people, base}, label: "people, empty bytes")
System.put_env("GEARED_SEED_PEOPLE", people)
System.put_env("GEARED_SEED_TEAMS", to_string(ceil(String.to_integer(people) / 10)))
System.put_env("GEARED_SEED_DAYS", "7")
Code.require_file("../priv/repo/scale_seeds.exs", __DIR__)
IO.inspect(size.(), label: "seed bytes")

{us, count} =
  :timer.tc(fn ->
    Stream.repeatedly(fn -> Rollups.run(256) end) |> Stream.take_while(&(&1 > 0)) |> Enum.sum()
  end)

IO.inspect({count, us / 1_000_000}, label: "rollups, seconds")
Repo.query!("VACUUM ANALYZE", [], timeout: :infinity)

IO.inspect(
  {size.() - base, Repo.query!("SELECT count(*), count(distinct session_id) FROM events").rows},
  label: "growth bytes, events, sessions"
)

false = Rollups.status().pending?
ExUnit.start(autorun: false, seed: 0, timeout: :infinity)

defmodule Capacity do
  use ExUnit.Case
  import Phoenix.LiveViewTest
  import Phoenix.ConnTest
  @endpoint GearedWeb.Endpoint

  defp rss do
    {kb, 0} = System.cmd("ps", ["-o", "rss=", "-p", System.pid()])
    kb |> String.trim() |> String.to_integer()
  end

  defp measure(name, request) do
    request.(0)

    samples =
      for i <- 1..20 do
        {elapsed, _} = :timer.tc(fn -> request.(i) end)
        {elapsed / 1000, rss()}
      end

    {times, memory} = Enum.unzip(samples)
    sorted = Enum.sort(times)

    IO.inspect({name, Enum.at(sorted, 9), Enum.at(sorted, 18), Enum.max(memory)},
      label: "path, p50 ms, p95 ms, max RSS KiB"
    )
  end

  test "connected pages" do
    today = Date.utc_today()

    for {path, selector} <- [{"/", "#home-markdown"}, {"/spend", "#spend-headline"}] do
      url = "#{path}?from=#{Date.add(today, -7)}&to=#{Date.add(today, -1)}"
      {:ok, view, _} = live(build_conn(), url)
      render_async(view, 30_000)
      assert has_element?(view, selector)

      measure(url, fn _ ->
        render_patch(view, url)
        render_async(view, 30_000)
      end)
    end
  end

  test "buffered writes" do
    measure("/v1/hooks", fn i ->
      body = Jason.encode!(%{session_id: "capacity-#{i}", hook_event_name: "Stop"})

      build_conn()
      |> Plug.Conn.put_req_header("content-type", "application/json")
      |> Plug.Conn.put_req_header("x-geared-agent", "codex")
      |> post("/v1/hooks", body)
      |> response(200)
    end)

    [[21]] =
      Repo.query!(
        "SELECT count(distinct session_id) FROM events WHERE session_id LIKE 'capacity-%'"
      ).rows
  end
end

%{failures: 0} = ExUnit.run()
