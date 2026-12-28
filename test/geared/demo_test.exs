unless Application.compile_env(:geared, :cloud) do
  defmodule Geared.DemoTest do
    use Geared.DataCase, async: true
    alias Geared.{Demo, Repo, Tenant}

    @tag timeout: 240_000
    test "sample reports stay separate from live telemetry across tasks and repeated visits" do
      refute Repo.exists?("events")
      assert {:ok, :ready} = Demo.prepare()
      assert Demo.ready?()

      count =
        Tenant.run(:demo, fn ->
          assert 3 == Repo.aggregate("teams", :count)
          assert Repo.exists?("pull_requests")
          assert Repo.exists?("session_hours")
          assert Geared.Rollups.ready_for_reports?()
          assert [false] == Tenant.each(fn -> Repo.exists?("events") end)
          Task.async(Tenant.wrap(fn -> Repo.aggregate("events", :count) end)) |> Task.await()
        end)

      assert count > 0
      assert {:ok, :ready} = Demo.prepare()
      assert count == Tenant.run(:demo, fn -> Repo.aggregate("events", :count) end)
      refute Repo.exists?("events")
      refute Repo.exists?("teams")
    end
  end
end
