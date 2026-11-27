defmodule GearedWeb.PeopleAccessTest do
  @moduledoc """
  The role rules of the per-person numbers. A member sees only their own
  numbers, a lead sees each person of their teams with only the data of
  those teams, and an admin sees everyone.
  """

  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Ingest}
  alias Geared.Analytics.People

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One Claude Code session of `email` for `team`, with a priced request.
  defp session(team, id, email, cost) do
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"
    common = [attr("session.id", id), attr("user.email", email)]

    Ingest.ingest(
      "logs",
      %{
        "resourceLogs" => [
          %{
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => at,
                    "body" => %{"stringValue" => "claude_code.api_request"},
                    "attributes" =>
                      common ++
                        [
                          attr("request_id", "r-#{id}"),
                          attr("cost_usd", "#{cost}"),
                          attr("model", "claude-opus-5-5")
                        ]
                  }
                ]
              }
            ]
          }
        ]
      },
      team
    )
  end

  defp filters(user, params \\ %{}) do
    {:ok, access} = Accounts.analytics_filters(Accounts.scope_for(user), params, :person)
    now = DateTime.utc_now()
    Map.merge(access, %{since: DateTime.add(now, -86_400), until: now})
  end

  setup do
    session("web", "w1", "wendy@acme.com", 3.0)
    session("web", "w2", "wally@acme.com", 4.0)
    session("api", "a1", "arno@acme.com", 7.0)
    # Pat works for both teams.
    session("web", "p1", "pat@acme.com", 1.0)
    session("api", "p2", "pat@acme.com", 20.0)

    %{
      admin: user_fixture(role: "admin"),
      lead: user_fixture(role: "lead", teams: ["web"]),
      member: user_fixture(email: "wendy@acme.com", role: "member", teams: ["web"])
    }
  end

  defp people(rows), do: rows |> Enum.map(& &1.person) |> Enum.sort()

  test "a member gets only their own numbers and their own person page", %{member: member} do
    assert people(People.numbers(filters(member))) == ["wendy@acme.com"]
    # Another person in the params changes nothing.
    assert :error =
             Accounts.analytics_filters(
               Accounts.scope_for(member),
               %{"person" => "wally@acme.com"},
               :person
             )

    conn = log_in_user(build_conn(), member)
    assert {:error, {:live_redirect, %{to: "/people/wendy%40acme.com"}}} = live(conn, ~p"/people")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/wally@acme.com")

    {:ok, own, _} = live(conn, ~p"/people/wendy@acme.com")
    assert has_element?(own, "#trend-leverage")
    assert has_element?(own, "#profile-models", "claude-opus-5-5")
  end

  test "a lead sees each person of their teams with only the data of their teams", %{lead: lead} do
    rows = People.numbers(filters(lead))
    assert people(rows) == ["pat@acme.com", "wally@acme.com", "wendy@acme.com"]
    # Pat spent $20 for the api team, which the lead does not lead.
    assert %{spend: 1.0} = Enum.find(rows, &(&1.person == "pat@acme.com"))

    conn = log_in_user(build_conn(), lead)
    {:ok, view, _} = live(conn, ~p"/people")
    assert has_element?(view, "#person-numbers-wally\\@acme\\.com")
    assert has_element?(view, "#person-numbers-pat\\@acme\\.com", "$1.00")
    refute has_element?(view, "#person-numbers-table", "arno")
    assert has_element?(view, "#person-map-chart")

    {:ok, team, _} = live(conn, ~p"/people?view=team")
    assert has_element?(team, "#fleet-chart-sessions")
    assert has_element?(team, "#fleet-subagents", "0")

    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people?team=api")

    # A person of another team has no data on the page of a lead.
    {:ok, arno, _} = live(conn, ~p"/people/arno@acme.com")
    assert has_element?(arno, "#profile-models", "No model requests")
    refute render(arno) =~ "$7.00"
  end

  test "an admin sees every person of every team", %{admin: admin} do
    rows = People.numbers(filters(admin))

    assert people(rows) == [
             "arno@acme.com",
             "pat@acme.com",
             "wally@acme.com",
             "wendy@acme.com"
           ]

    assert %{spend: 21.0} = Enum.find(rows, &(&1.person == "pat@acme.com"))

    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/people?sort=spend&dir=desc")

    order =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#person-numbers-table tbody tr")
      |> Enum.map(&LazyHTML.attribute(&1, "id"))
      |> List.flatten()

    assert order == [
             "person-numbers-pat@acme.com",
             "person-numbers-arno@acme.com",
             "person-numbers-wally@acme.com",
             "person-numbers-wendy@acme.com"
           ]

    {:ok, page, _} = live(log_in_user(build_conn(), admin), ~p"/people/arno@acme.com")
    assert has_element?(page, "#profile-models", "claude-opus-5-5")
  end
end
