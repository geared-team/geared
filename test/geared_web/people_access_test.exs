defmodule GearedWeb.PeopleAccessTest do
  @moduledoc """
  The role rules of the per-person numbers. A member sees only their own
  numbers, and admins and leads see everyone.
  """

  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Ingest}
  alias Geared.Analytics.People

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One Claude Code session of `email` for `team`, with a priced request
  # `ago` seconds before now.
  defp session(team, id, email, cost, ago \\ 3600) do
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -ago), :nanosecond)}"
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

  # A merged pull request of `session`, linked through the hook, that
  # merged `ago` seconds before now.
  defp merged(session, number, ago) do
    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/acme/web/pull/#{number}"}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    now = DateTime.utc_now(:second)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/web/pull/#{number}",
      repo: "acme/web",
      number: number,
      state: "merged",
      additions: 10,
      opened_at: DateTime.add(now, -ago - 3600),
      merged_at: DateTime.add(now, -ago),
      closed_at: DateTime.add(now, -ago),
      synced_at: now
    })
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

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#person-numbers-table tbody tr")
    |> Enum.map(&LazyHTML.attribute(&1, "id"))
    |> List.flatten()
  end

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

    assert {:error, {:live_redirect, %{to: "/people/wendy%40acme.com"}}} =
             live(conn, ~p"/adoption")

    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/wally@acme.com")

    {:ok, own, _} = live(conn, ~p"/people/wendy@acme.com")
    assert has_element?(own, "#trend-chart-leverage")
    assert has_element?(own, "#profile-models", "claude-opus-5-5")
  end

  test "the map of home shows a member only their own dot, and a lead every person",
       %{member: member, lead: lead} do
    dots = fn user ->
      {:ok, home, _} = live(log_in_user(build_conn(), user), ~p"/")

      home
      |> element("#leverage-map")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("title")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.split(":") |> hd()))
      |> Enum.filter(&String.contains?(&1, "@"))
      |> Enum.sort()
    end

    assert dots.(member) == ["wendy@acme.com"]
    assert dots.(lead) == ["arno@acme.com", "pat@acme.com", "wally@acme.com", "wendy@acme.com"]
  end

  test "a person page says who can see it", %{lead: lead, member: member} do
    {:ok, own, _} = live(log_in_user(build_conn(), member), ~p"/people/wendy@acme.com")
    assert has_element?(own, "#who-can-see", "You, the admins and the leads can see this page.")

    conn = log_in_user(build_conn(), lead)
    {:ok, wendy, _} = live(conn, ~p"/people/wendy@acme.com")

    assert has_element?(
             wendy,
             "#who-can-see",
             "wendy, the admins and the leads can see this page."
           )

    # Pat has no account, so Pat cannot open the page.
    {:ok, pat, _} = live(conn, ~p"/people/pat@acme.com")
    assert has_element?(pat, "#who-can-see", "Admins and leads can see this page.")
  end

  test "a person page says you or the person where a team page says people",
       %{admin: admin, lead: lead, member: member} do
    records =
      for i <- 1..5 do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_decision"},
          "attributes" => [
            attr("session.id", "w1"),
            attr("user.email", "wendy@acme.com"),
            attr("tool_name", "WebFetch"),
            attr("decision", "accept"),
            attr("source", "user_temporary"),
            attr("tool_use_id", "fetch-#{i}")
          ]
        }
      end

    Ingest.ingest(
      "logs",
      %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]},
      "web"
    )

    {:ok, own, _} = live(log_in_user(build_conn(), member), ~p"/people/wendy@acme.com")

    assert has_element?(
             own,
             "#finding-permission-WebFetch",
             "You approved WebFetch by hand 5 times."
           )

    assert has_element?(own, "#answer-text", "You delivered")
    assert has_element?(own, ~s(#own-labels[href^="/labels?"]))

    {:ok, wendy, _} = live(log_in_user(build_conn(), lead), ~p"/people/wendy@acme.com")
    assert has_element?(wendy, "#finding-permission-WebFetch", "Wendy approved WebFetch")
    assert has_element?(wendy, "#answer-text", "Wendy delivered")
    # Labels shows only the turns of the login, so only the own page links it.
    refute has_element?(wendy, "#own-labels")

    {:ok, home, _} = live(log_in_user(build_conn(), admin), ~p"/")
    assert has_element?(home, "#finding-permission-WebFetch", "People approved WebFetch")
    assert has_element?(home, "#leverage", "Each dot is one person in this period")
  end

  test "a member sees the team numbers of a team of one person, and still only their own person page" do
    session("data", "d1", "dana@acme.com", 5.0)
    mo = user_fixture(email: "mo@acme.com", role: "member", teams: ["data"])
    conn = log_in_user(build_conn(), mo)

    {:ok, home, _} = live(conn, ~p"/")
    assert has_element?(home, "#by-team-data", "$5.00")
    refute render(home) =~ "Fewer than"

    assert {:error, {:live_redirect, %{to: "/people/mo%40acme.com"}}} = live(conn, ~p"/adoption")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/dana@acme.com")
    assert people(People.numbers(filters(mo))) == []
  end

  test "a lead sees every person with all their data", %{lead: lead} do
    rows = People.numbers(filters(lead))
    assert people(rows) == ["arno@acme.com", "pat@acme.com", "wally@acme.com", "wendy@acme.com"]
    assert %{spend: 21.0} = Enum.find(rows, &(&1.person == "pat@acme.com"))

    conn = log_in_user(build_conn(), lead)
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#person-numbers-arno\\@acme\\.com", "$7.00")
    refute has_element?(view, "#person-map")

    {:ok, arno, _} = live(conn, ~p"/people/arno@acme.com")
    assert has_element?(arno, "#profile-models", "claude-opus-5-5")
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

    conn = log_in_user(build_conn(), admin)

    # The table opens sorted by name with the adoption columns. The outcome
    # ratios show only with the switch, and no URL sorts by a hidden ratio.
    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#sort-person .hero-chevron-up-micro")
    assert has_element?(view, "#sort-stage")
    assert has_element?(view, "#sort-days")
    refute has_element?(view, "#sort-leverage")
    assert has_element?(view, ~s(#outcomes-switch[aria-checked="false"][href*="outcomes=1"]))

    {:ok, view, _} = live(conn, ~p"/adoption?sort=leverage&dir=desc")
    assert has_element?(view, "#sort-person .hero-chevron-up-micro")

    {:ok, view, _} = live(conn, ~p"/adoption?outcomes=1")
    assert has_element?(view, ~s(#outcomes-switch[aria-checked="true"]))

    assert has_element?(
             view,
             ~s(#sort-leverage[href*="sort=leverage"][href*="dir=desc"][href*="outcomes=1"])
           )

    assert row_ids(view) == [
             "person-numbers-arno@acme.com",
             "person-numbers-pat@acme.com",
             "person-numbers-wally@acme.com",
             "person-numbers-wendy@acme.com"
           ]

    {:ok, view, _} = live(conn, ~p"/adoption?sort=spend&dir=desc")

    assert row_ids(view) == [
             "person-numbers-pat@acme.com",
             "person-numbers-arno@acme.com",
             "person-numbers-wally@acme.com",
             "person-numbers-wendy@acme.com"
           ]

    {:ok, page, _} = live(log_in_user(build_conn(), admin), ~p"/people/arno@acme.com")
    assert has_element?(page, "#profile-models", "claude-opus-5-5")
  end

  test "a value shows the change from the previous period, gray for a low confidence ratio",
       %{admin: admin} do
    day = 86_400
    # The data starts 15 days ago, so it covers the 7 days before the last 7 days.
    session("api", "old", "arno@acme.com", 1.0, 15 * day)
    session("web", "w0", "wendy@acme.com", 6.0, 10 * day)
    merged("w0", 20, 10 * day)
    merged("w1", 21, 3600)

    now = DateTime.utc_now()
    {:ok, access} = Accounts.analytics_filters(Accounts.scope_for(admin), %{}, :person)
    f = Map.merge(access, %{since: DateTime.add(now, -7 * day), until: now})
    wendy = Enum.find(People.numbers(f), &(&1.person == "wendy@acme.com"))
    assert %{spend: 3.0, deliveries: 1, previous: %{spend: 6.0, deliveries: 1}} = wendy
    assert wendy.small.cost

    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/adoption?range=7d&outcomes=1")

    [row] =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#person-numbers-wendy\\@acme\\.com")
      |> Enum.to_list()

    # Spend fell from $6 to $3: a neutral change, without a word. Cost also
    # fell from $6 to $3, but from one delivery, so its change is within
    # noise and its value has the low confidence label.
    text = LazyHTML.text(row)
    assert length(String.split(text, "↓ 50%")) == 3
    assert length(String.split(text, "↓ 50%, within noise")) == 2
    assert text =~ "Low confidence: 1 change"
    refute text =~ "better"
  end
end
