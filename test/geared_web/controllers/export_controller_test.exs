defmodule GearedWeb.ExportControllerTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.Activity
  alias Geared.Activity.Event

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # One priced request for each `{session, email, cost}`, in one payload
  # of `team`.
  defp sessions(team, rows) do
    records =
      for {id, email, cost} <- rows do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", email),
            attr("request_id", "r-#{id}"),
            attr("cost_usd", "#{cost}")
          ]
        }
      end

    Geared.Ingest.ingest(
      "logs",
      %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]},
      %{"team.name" => team}
    )
  end

  defp csv(conn, path) do
    conn = get(conn, path)
    assert response_content_type(conn, :csv)
    [header | rows] = conn |> response(200) |> String.split("\r\n", trim: true)
    {String.split(header, ","), Enum.map(rows, &String.split(&1, ","))}
  end

  defp column(header, rows, label) do
    i = Enum.find_index(header, &(&1 == label))
    Enum.map(rows, &Enum.at(&1, i))
  end

  test "the sessions CSV has all rows of the page query, and its totals match the page", %{
    conn: conn
  } do
    sessions("web", for(i <- 1..55, do: {"w#{i}", "ana@acme.com", i * 0.5}))
    sessions("api", [{"a1", "cy@acme.com", 100.0}])
    team_fixture("web")

    {:ok, view, _html} = live(conn, ~p"/sessions?team=web")
    assert has_element?(view, "#answer-text", "55 sessions cost $770.00")

    href =
      view
      |> element("#sessions-table-export")
      |> render()
      |> then(&Regex.run(~r/href="([^"]+)"/, &1))
      |> List.last()
      |> String.replace("&amp;", "&")

    {header, rows} = csv(conn, href)

    # The table on the page shows a part of the CSV columns, in the same
    # order. The CSV keeps every column, also the estimated cost that the
    # page marks under the cost.
    shown =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#sessions-table thead th")
      |> Enum.map(&(&1 |> LazyHTML.text() |> String.trim()))

    assert shown == Enum.filter(header, &(&1 in shown))
    assert header == Enum.map(GearedWeb.SessionsLive.columns(), & &1.label)

    assert length(rows) == 55
    assert column(header, rows, "Team") |> Enum.uniq() == ["web"]

    cost = header |> column(rows, "Token cost (USD)") |> Enum.sum_by(&String.to_float/1)
    assert_in_delta cost, 770.0, 1.0e-6
  end

  test "the pull request CSV has every pull request, the page shows 50", %{conn: conn} do
    Activity.insert(
      Event,
      for n <- 1..52 do
        %{
          source: "import",
          source_key: "pr:#{n}",
          agent: "claude_code",
          name: "test",
          kind: "pull_request",
          session_id: "s#{n}",
          time: DateTime.utc_now(),
          data: %{
            "url" => "https://github.com/acme/api/pull/#{n}",
            "repo" => "acme/api",
            "number" => n
          },
          attributes: %{}
        }
      end
    )

    {:ok, view, _html} = live(conn, ~p"/delivery?sort=pull_request&dir=asc")
    assert has_element?(view, "#pull-request-pager", "Showing 1 to 50 of 52")
    assert has_element?(view, "#pull-request-table-export", "Export 52 rows as CSV")

    {header, rows} = csv(conn, ~p"/export/pull-requests?sort=pull_request&dir=asc")
    assert hd(header) == "Pull request"
    assert length(rows) == 52
    assert hd(hd(rows)) == "https://github.com/acme/api/pull/1"
    assert hd(List.last(rows)) == "https://github.com/acme/api/pull/52"
  end

  # A Claude Code request of `model` with tokens of each type, an hour ago.
  defp request(session, email, model, cost) do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", email),
                    attr("request_id", "r-#{session}-#{model}"),
                    attr("model", model),
                    attr("cost_usd", "#{cost}"),
                    attr("input_tokens", "1001"),
                    attr("output_tokens", "333"),
                    attr("cache_read_tokens", "20000"),
                    attr("cache_creation_tokens", "4000")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp commit(session, repo, sha) do
    Geared.Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{sha}",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main #{sha}] x"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:#{repo}.git",
        "x-geared-head" => sha <> "e93222e276ea5f7b40607a5ed925b2f96"
      }
    )
  end

  test "the cost lines CSV has a day column and adds up to the token cost of the page", %{
    conn: conn
  } do
    request("s1", "ana@acme.com", "claude-sonnet-5-5", 1 / 3)
    request("s2", "bo@acme.com", "claude-opus-5-5", 2.1)
    # A model without a list price keeps its cost whole.
    request("s2", "bo@acme.com", "mystery-model", 0.25)
    # s1 works in two repositories, so each gets half of its cost.
    commit("s1", "acme/api", "a07bb86")
    commit("s1", "acme/web", "b07bb86")

    {header, rows} = csv(conn, ~p"/export/cost-lines?range=7d")

    assert header ==
             ~w(Day Person Team Agent Model Repository) ++
               ["Token type", "Tokens", "Token cost (USD)"]

    assert Enum.all?(column(header, rows, "Day"), &match?({:ok, _}, Date.from_iso8601(&1)))

    range = GearedWeb.DateRange.parse(%{"range" => "7d"}, "30d")
    access = %{teams: :all, chosen_teams: nil, person: nil, agent: nil, visible: :all}
    spend = Geared.Analytics.headline(GearedWeb.DateRange.filters(range, access)).cost
    costs = for c <- column(header, rows, "Token cost (USD)"), c != "", do: String.to_float(c)
    # Each line is rounded to cents.
    assert_in_delta Enum.sum(costs), spend, length(rows) * 0.005
    assert_in_delta spend, 1 / 3 + 2.35, 1.0e-9

    lines = Enum.map(rows, &Map.new(Enum.zip(header, &1)))
    s1 = Enum.filter(lines, &(&1["Person"] == "ana@acme.com"))

    assert s1 |> Enum.map(& &1["Repository"]) |> Enum.uniq() |> Enum.sort() ==
             ~w(acme/api acme/web)

    # Half of each type of the 1,001 input tokens of s1, rounded.
    assert for(l <- s1, l["Token type"] == "input", do: l["Tokens"]) == ["501", "501"]

    # Its tokens stay on their types, and its cost is on one line.
    mystery = Enum.filter(lines, &(&1["Model"] == "mystery-model"))

    assert Enum.map(mystery, &{&1["Token type"], &1["Tokens"], &1["Token cost (USD)"]}) == [
             {"input", "1001", ""},
             {"cache read", "20000", ""},
             {"cache write", "4000", ""},
             {"output", "333", ""},
             {"not split", "", "0.25"}
           ]
  end

  test "no CSV export has a number with an exponent or more than 4 decimals", %{conn: conn} do
    request("s1", "ana@acme.com", "claude-sonnet-5-5", 3.637978807091713e-11)
    request("s2", "bo@acme.com", "claude-opus-5-5", 5024.2173000000075)
    request("s3", "cy@acme.com", "claude-sonnet-5-5", 1 / 3)
    commit("s3", "acme/api", "c07bb86")

    for table <- GearedWeb.ExportController.tables() do
      {_header, rows} = csv(conn, "/export/#{table}?range=7d")

      for row <- rows, cell <- row do
        refute cell =~ ~r/^-?\d+(\.\d+)?[eE][+-]?\d+$/, "#{table}: #{cell}"
        refute cell =~ ~r/^-?\d+\.\d{5,}$/, "#{table}: #{cell}"
      end
    end
  end

  test "the CSV refuses a viewer without access to the data", %{conn: conn} do
    sessions("export-web", [{"w1", "eve@export.test", 1.0}, {"w2", "eli@export.test", 2.0}])
    sessions("export-api", [{"a1", "eda@export.test", 3.0}])

    member = user_fixture(email: "eve@export.test", role: "member", teams: ["export-web"])
    lead = user_fixture(role: "lead", teams: ["export-web"])
    member_conn = log_in_user(conn, member)

    # A member gets only their own sessions, and no other person or the people table.
    {_header, rows} = csv(member_conn, ~p"/export/sessions")
    assert Enum.map(rows, &hd/1) == ["w1"]
    assert member_conn |> get(~p"/export/sessions?person=eli@export.test") |> response(403)
    assert member_conn |> get(~p"/export/people") |> response(403)

    assert [%{email: email, action: "Started CSV export for sessions", time: %DateTime{}}] =
             Geared.Instance.recent()

    assert email == member.email

    # A lead gets every team and every person.
    lead_conn = log_in_user(build_conn(), lead)
    {_header, rows} = csv(lead_conn, ~p"/export/sessions")
    assert rows |> Enum.map(&hd/1) |> Enum.sort() == ["a1", "w1", "w2"]

    {header, rows} = csv(lead_conn, ~p"/export/people")

    assert column(header, rows, "Person") |> Enum.sort() ==
             ["eda@export.test", "eli@export.test", "eve@export.test"]

    assert build_conn() |> get(~p"/export/sessions") |> redirected_to() == ~p"/users/log-in"
    assert lead_conn |> get(~p"/export/nothing") |> response(404)
  end
end
