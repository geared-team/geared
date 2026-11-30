defmodule GearedWeb.PeopleAccessTest do
  @moduledoc """
  The role rules of the per-person numbers. A member sees only their own
  numbers, a lead sees each person of their teams with only the data of
  those teams, and an admin sees everyone.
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
    assert {:error, {:live_redirect, %{to: "/people/wendy%40acme.com"}}} = live(conn, ~p"/people")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/wally@acme.com")

    {:ok, own, _} = live(conn, ~p"/people/wendy@acme.com")
    assert has_element?(own, "#trend-leverage")
    assert has_element?(own, "#profile-models", "claude-opus-5-5")
  end

  test "the Leverage map of home shows a member only their own dot, and a lead each person of their teams",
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
    assert dots.(lead) == ["pat@acme.com", "wally@acme.com", "wendy@acme.com"]
  end

  test "a person page names who can see it", %{lead: lead, member: member} do
    lead_name = lead.email |> String.split("@") |> hd()

    {:ok, own, _} = live(log_in_user(build_conn(), member), ~p"/people/wendy@acme.com")

    assert has_element?(
             own,
             "#who-can-see",
             "Who can see this page: you, the lead of web (#{lead_name}) and the admins."
           )

    conn = log_in_user(build_conn(), lead)
    {:ok, wendy, _} = live(conn, ~p"/people/wendy@acme.com")

    assert has_element?(
             wendy,
             "#who-can-see",
             "Who can see this page: wendy, the lead of web (you) and the admins."
           )

    # Pat has data in two teams and no account. The teams come from the data
    # of Pat, not from the teams of the viewer.
    api_lead = user_fixture(email: "ali@acme.com", role: "lead", teams: ["api"])
    {:ok, pat, _} = live(conn, ~p"/people/pat@acme.com")

    assert has_element?(
             pat,
             "#who-can-see",
             "Who can see this page: the lead of api (ali), the lead of web (you) and the admins."
           )

    {:ok, pat, _} = live(log_in_user(build_conn(), api_lead), ~p"/people/pat@acme.com")

    assert has_element?(
             pat,
             "#who-can-see",
             "the lead of api (you), the lead of web (#{lead_name})"
           )

    # A lead on their own page shows once, and a lead of another team does
    # not learn the teams of the person.
    session("web", "l1", lead.email, 1.0)
    {:ok, own, _} = live(conn, ~p"/people/#{lead.email}")
    assert has_element?(own, "#who-can-see", "Who can see this page: you and the admins.")

    {:ok, arno, _} = live(conn, ~p"/people/arno@acme.com")
    refute has_element?(arno, "#who-can-see")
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

    assert has_element?(own, "#leverage", "Each dot is one week of work by you:")

    {:ok, wendy, _} = live(log_in_user(build_conn(), lead), ~p"/people/wendy@acme.com")
    assert has_element?(wendy, "#finding-permission-WebFetch", "Wendy approved WebFetch")
    assert has_element?(wendy, "#leverage", "Each dot is one week of work by wendy:")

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

    assert {:error, {:live_redirect, %{to: "/people/mo%40acme.com"}}} = live(conn, ~p"/people")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/dana@acme.com")
    assert people(People.numbers(filters(mo))) == []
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

    conn = log_in_user(build_conn(), admin)

    # The table opens sorted by name, and an output column stays a choice.
    {:ok, view, _} = live(conn, ~p"/people")
    assert has_element?(view, "#sort-person .hero-chevron-up-micro")
    assert has_element?(view, ~s(#sort-leverage[href*="sort=leverage"][href*="dir=desc"]))

    assert row_ids(view) == [
             "person-numbers-arno@acme.com",
             "person-numbers-pat@acme.com",
             "person-numbers-wally@acme.com",
             "person-numbers-wendy@acme.com"
           ]

    {:ok, view, _} = live(conn, ~p"/people?sort=spend&dir=desc")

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

    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/people?range=7d")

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
    assert text =~ "Low confidence: 1 delivery"
    refute text =~ "better"
  end
end
