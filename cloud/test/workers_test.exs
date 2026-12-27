defmodule GearedCloud.WorkersTest do
  use Geared.DataCase, async: false

  alias Geared.{Activity, Integrations, Notify, Outcomes, Retention, Tenant}
  alias Geared.Operations.History
  alias Geared.Rollups.Worker
  alias GearedCloud.Organizations

  setup do
    owner = %{email: "worker@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(owner, :organization, "Workers"), owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    id = Repo.one!(from o in "organizations", where: o.slug == ^slug, select: o.id)
    %{id: id}
  end

  test "the environment token and the scheduled sync result stay in the original organization", %{
    id: id
  } do
    assert Integrations.status(:github) == :environment
    tick(Outcomes.Scheduler)
    assert {%DateTime{}, 0} = Outcomes.Scheduler.last_run()

    Tenant.run(id, fn ->
      assert Outcomes.Scheduler.last_run() == :waiting
      assert History.latest() == []
      assert Outcomes.status() == :no_token
      admin = Repo.get_by!(Geared.Accounts.User, email: "worker@example.invalid")
      assert {:ok, _} = Integrations.save(admin, :github, %{"token" => "tenant-token"})
      assert Outcomes.GitHub.token() == "tenant-token"
    end)

    assert Outcomes.GitHub.token() == "test-token"
  end

  test "retention and notification runs use each organization's settings and history", %{id: id} do
    Tenant.run(id, fn -> Retention.save_setting(%{raw_days: 32}) end)
    tick(Retention)
    tick(Notify.Scheduler)

    assert Map.new(History.latest()) == %{"retention" => "skipped", "notifications" => "ok"}

    assert Tenant.run(id, fn -> Map.new(History.latest()) end) == %{
             "retention" => "ok",
             "notifications" => "ok"
           }
  end

  test "only the original organization uses the public rollup pool", %{id: id} do
    Tenant.run(id, fn -> Geared.Rollups.enqueue(["private"]) end)

    results =
      Worker.each(Worker.Repo, fn ->
        case Tenant.id() do
          nil -> {:public, Repo.get_dynamic_repo()}
          org -> {org, Geared.Rollups.run()}
        end
      end)

    assert {:public, Worker.Repo} in results
    assert {id, 1} in results
    assert Repo.get_dynamic_repo() == Repo
    assert Tenant.run(id, &Geared.Rollups.run/0) == 0
  end

  test "both immediate and delayed activity messages use the organization's topic", %{id: id} do
    interval = Application.get_env(:geared, :broadcast_interval_ms)

    on_exit(fn ->
      Application.put_env(:geared, :broadcast, false)

      if interval,
        do: Application.put_env(:geared, :broadcast_interval_ms, interval),
        else: Application.delete_env(:geared, :broadcast_interval_ms)
    end)

    Application.put_env(:geared, :broadcast, true)
    Application.put_env(:geared, :broadcast_interval_ms, 100)
    topic = Tenant.run(id, &Activity.topic/0)
    refute topic == Activity.topic()
    Phoenix.PubSub.subscribe(Geared.PubSub, topic)
    Activity.broadcast(:public)

    Tenant.run(id, fn ->
      Activity.broadcast(:first)
      Activity.broadcast(:second)
    end)

    assert_received {:ingested, :first}
    assert_receive {:ingested, :second}, 1000
    refute_received {:ingested, :public}
  end

  defp tick(worker) do
    pid = start_supervised!({worker, enabled: true, first_run: :timer.hours(1)})
    send(pid, :tick)
    _ = :sys.get_state(pid)
  end
end
