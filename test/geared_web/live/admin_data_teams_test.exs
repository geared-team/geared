defmodule GearedWeb.AdminDataTeamsTest do
  @moduledoc "The Admin card that creates teams from the team names in the data."

  use GearedWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Ingest, Repo}
  alias Geared.Accounts.{Scope, Team}
  alias Geared.Activity.Event
  alias Geared.Analytics.Query

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # The team names start with "card" because no other test uses them: two
  # async tests that insert the same team name can deadlock.

  # One prompt of `email` under the team name `team`, `days` before now.
  defp prompt(email, team, days) do
    at = DateTime.add(DateTime.utc_now(), -days * 86_400)

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [
                    attr("session.id", "#{email}-#{team}-#{days}"),
                    attr("user.email", email),
                    attr("prompt_length", "40")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp admin_view(conn) do
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/admin")
    view
  end

  test "with teams off, the card lists the names and one click turns the teams on",
       %{conn: conn} do
    prompt("ana@acme.com", "card-web", 1)
    prompt("bob@acme.com", "card-web", 3)
    prompt("cid@acme.com", "card-api", 2)
    prompt("ana@acme.com", "card-api", 5)
    refute Accounts.teams?()

    view = admin_view(conn)
    assert has_element?(view, "#data-team-0", "card-api")
    assert has_element?(view, "#data-team-0 td:nth-child(2)", "2")
    assert has_element?(view, "#data-team-0-shared", "1 person also sends under another name.")
    assert has_element?(view, "#data-team-1", "card-web")
    assert has_element?(view, "#data-team-1 td:nth-child(2)", "2")

    view |> element("#create-data-teams") |> render_click()

    assert Accounts.teams?()
    assert Enum.map(Accounts.list_teams(), & &1.name) == ["card-api", "card-web"]
    refute has_element?(view, "#data-teams")

    # The events land in the team of their name without a membership.
    {:ok, filters} = Accounts.analytics_filters(Scope.open(), %{"team" => "card-web"}, :team)

    people =
      from(e in Event, select: fragment("?->>'user.email'", e.attributes), distinct: true)
      |> Query.access(filters)
      |> Repo.all()

    assert Enum.sort(people) == ["ana@acme.com", "bob@acme.com"]
    assert Repo.aggregate(Query.access(Event, filters), :count) == 2
  end

  test "names that differ in case or spaces are one row and one team, and an old setup team becomes an admin team",
       %{conn: conn} do
    Repo.insert!(%Team{name: "Card-Growth"})
    prompt("ana@acme.com", "card-growth", 1)
    prompt("bob@acme.com", "card-growth", 1)
    prompt("cid@acme.com", "Card-Growth ", 1)
    prompt("dan@acme.com", "Team A", 1)
    refute Accounts.teams?()

    view = admin_view(conn)
    assert has_element?(view, "#data-team-0", "Card-Growth")
    assert has_element?(view, "#data-team-0 td:nth-child(2)", "3")
    assert has_element?(view, "#data-team-0-spellings", ~s(Also sent as "card-growth".))
    assert has_element?(view, "#data-team-1-invalid")
    refute has_element?(view, "#data-team-2")

    view |> element("#create-data-teams") |> render_click()

    assert [%Team{name: "Card-Growth", admin_made: true}] = Accounts.list_teams()
    assert Accounts.teams?()

    # The team gets the events of every spelling.
    {:ok, filters} = Accounts.analytics_filters(Scope.open(), %{"team" => "card-growth"}, :team)
    assert Repo.aggregate(Query.access(Event, filters), :count) == 3
  end
end
