defmodule GearedWeb.ExportControllerTest do
  use GearedWeb.ConnCase, async: true, group: :pull_requests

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
      team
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
    assert has_element?(view, "#sessions", "55 sessions, $770.00")

    href =
      view
      |> element("#sessions-table-export")
      |> render()
      |> then(&Regex.run(~r/href="([^"]+)"/, &1))
      |> List.last()
      |> String.replace("&amp;", "&")

    {header, rows} = csv(conn, href)

    # The table on the page shows a part of the CSV columns, in the same
    # order. The CSV keeps every column.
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

    cost = header |> column(rows, "Cost (USD)") |> Enum.sum_by(&String.to_float/1)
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
