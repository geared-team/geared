unless Application.compile_env(:geared, :cloud) do
  defmodule Geared.Demo.SeedTest do
    use Geared.DataCase, async: true

    alias Geared.{Accounts, Demo, Tenant}

    test "the demo seed rejects the public schema" do
      assert_raise ArgumentError, ~r/geared_demo/, fn ->
        Repo.transact(fn -> Demo.Seed.load!() end)
      end
    end

    @tag timeout: 240_000
    test "the demo has four weeks of activity for ten people on three teams" do
      assert {:ok, :ready} = Demo.prepare()

      Tenant.run(:demo, fn ->
        assert Geared.Outcomes.status() == :ok
        latest = Repo.aggregate(Geared.Activity.Event, :max, :time)
        snapshot = Repo.aggregate(Geared.Outcomes.PullRequest, :max, :synced_at)
        assert DateTime.compare(snapshot, latest) == :eq
        assert Accounts.teams?()
        assert Enum.map(Accounts.list_teams(), & &1.name) == ~w(data growth platform)

        assert Map.new(Accounts.data_teams(), &{&1.name, &1.people}) == %{
                 "data" => 3,
                 "growth" => 4,
                 "platform" => 3
               }

        assert %{rows: [[10, 28, ~w(claude_code codex cursor), true, true]]} =
                 Repo.query!("""
                 SELECT count(DISTINCT attributes->>'user.email'), count(DISTINCT time::date),
                        array_agg(DISTINCT agent ORDER BY agent),
                        bool_or((data->>'cost_usd')::float > 0),
                        bool_or(starts_with(data->>'tool', 'mcp__'))
                 FROM events
                 """)

        assert Repo.exists?("session_skills")
        assert Repo.exists?("direct_deliveries")
        assert Repo.aggregate("annotations", :count) == 3

        assert %{rows: [["agent"], ["human"]]} =
                 Repo.query!(
                   "SELECT DISTINCT author_kind FROM pull_requests ORDER BY author_kind"
                 )
      end)
    end
  end
end
