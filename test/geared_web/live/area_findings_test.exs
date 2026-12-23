defmodule GearedWeb.AreaFindingsTest do
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Geared.{Accounts, Repo}
  alias Geared.Accounts.Scope
  alias Geared.Analytics.FindingReport
  alias GearedWeb.{DateRange, Leverage}

  setup do
    :ok =
      :telemetry.attach(
        __MODULE__,
        [:geared, :analytics, :findings],
        &__MODULE__.observe/4,
        self()
      )

    on_exit(fn -> :telemetry.detach(__MODULE__) end)

    records =
      for i <- 1..5 do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" =>
            for {key, value} <- [
                  {"session.id", "finding#{i}"},
                  {"request_id", "finding#{i}"},
                  {"model", "claude-opus-5-5"},
                  {"output_tokens", "15000"},
                  {"cache_read_tokens", "1000000"}
                ] do
              %{"key" => key, "value" => %{"stringValue" => value}}
            end
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]
    })

    {:ok, access} = Accounts.analytics_filters(Scope.open(), %{}, :team)
    %{filters: DateRange.filters(DateRange.parse(%{}, "30d"), Map.put(access, :team_names, %{}))}
  end

  def observe(_, _, %{hit: hit}, pid), do: send(pid, {:hit, hit})

  test "default navigation shares one ranking and a correction refreshes it", %{conn: conn} do
    for {path, hit} <- [{"/permissions", false}, {"/spend", true}, {"/context", true}] do
      {:ok, view, _} = live(conn, path)
      render_async(view, 5000)
      assert_receive {:hit, ^hit}
      assert has_element?(view, "#trim")
      if path == "/context", do: assert(has_element?(view, "#finding-savings-model"))
    end

    Repo.query!("DELETE FROM events WHERE session_id = 'finding1'")
    {:ok, view, _} = live(conn, "/context")
    render_async(view, 5000)
    assert_receive {:hit, false}
    refute has_element?(view, "#finding-savings-model")
  end

  test "concurrent readers share work and apply their own links", %{filters: filters} do
    tasks =
      for range <- ["7d", "30d"] do
        Task.async(fn ->
          {:ok, findings} = FindingReport.load(Scope.open(), filters)

          Leverage.area_findings(findings, ["/context"], %{"range" => range})
          |> Enum.find(&(&1.id == "savings-model"))
        end)
      end

    [a, b] = Task.await_many(tasks)
    assert a.link =~ "range=7d"
    assert b.link =~ "range=30d"
    assert a.savings.link =~ "range=7d"
    assert b.savings.link =~ "range=30d"
    assert_receive {:hit, false}
    assert_receive {:hit, true}
  end

  test "a member cannot reuse unrestricted findings after a role change", %{filters: filters} do
    user = Geared.AccountsFixtures.user_fixture(role: "lead")
    scope = Scope.for_user(user)
    assert {:ok, [_ | _]} = FindingReport.load(scope, filters)
    assert {:ok, _} = Accounts.update_user_role(user, "member")
    assert {:error, :forbidden} = FindingReport.load(scope, filters)
    assert {:ok, _} = FindingReport.load(scope, %{filters | visible: [user.email]})

    assert {:error, :forbidden} =
             FindingReport.load(scope, %{
               filters
               | visible: [user.email],
                 person: "other@example.com"
             })
  end
end
