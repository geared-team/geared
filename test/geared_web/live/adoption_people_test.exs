defmodule GearedWeb.AdoptionPeopleTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  # A `claude -p` session: agent work without a human prompt.
  defp agent_only do
    body =
      Geared.Fixtures.otlp("claude_logs")
      |> put_in(
        [
          Access.key!("resourceLogs"),
          Access.all(),
          "scopeLogs",
          Access.all(),
          "logRecords",
          Access.all(),
          "timeUnixNano"
        ],
        "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"
      )

    Geared.Ingest.ingest("logs", body)
  end

  # An interactive session with one human prompt `ago` seconds ago: one
  # active day. `headers` can add a team.
  defp prompt(session, email, ago \\ 3600, headers \\ %{}) do
    at = DateTime.to_unix(DateTime.utc_now()) - ago

    for {event, offset, extra} <- [
          {"UserPromptSubmit", 0, %{"prompt_id" => "#{session}-1", "prompt_origin" => "human"}},
          {"Stop", 600, %{}}
        ] do
      Geared.Ingest.hook(
        Map.merge(
          %{"session_id" => session, "hook_event_name" => event, "user_email" => email},
          extra
        ),
        Map.merge(headers, %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{at + offset}"
        })
      )
    end
  end

  defp row_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#person-numbers-table tbody tr")
    |> Enum.map(&(&1 |> LazyHTML.attribute("id") |> hd()))
  end

  test "one person with only agent work: the answer and the stages agree", %{conn: conn} do
    agent_only()

    {:ok, view, _} = live(conn, ~p"/adoption")

    assert has_element?(view, "#answer-text", "0 people used the agents in the last 30 days")
    assert has_element?(view, "#answer-text", "1 other person excluded: no human prompts")
    assert has_element?(view, "#habit-none-not_started", "1")
    refute has_element?(view, "#habit-none-tried")

    prompt("s1", "redacted-user.email")

    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#answer-text", "1 person used the agents in the last 30 days.")
    refute has_element?(view, "#answer-text", "other person")
    assert has_element?(view, "#habit-none-tried", "1")
    refute has_element?(view, "#habit-none-not_started")
  end

  test "a stage count opens the list of exactly those people", %{conn: conn} do
    agent_only()
    prompt("a1", "ana@acme.dev")
    prompt("b1", "bo@acme.dev")

    {:ok, view, _} = live(conn, ~p"/adoption")
    assert has_element?(view, "#habit-none-tried", "2")

    all =
      ~w(person-numbers-ana@acme.dev person-numbers-bo@acme.dev person-numbers-redacted-user.email)

    assert Enum.sort(row_ids(view)) == all

    view |> element("#habit-none-tried") |> render_click()
    assert_patch(view, "/adoption?stage=tried")
    assert has_element?(view, "#people-filter", "Tried: 2 people")
    assert row_ids(view) == ["person-numbers-ana@acme.dev", "person-numbers-bo@acme.dev"]

    {:ok, view, _} = live(conn, ~p"/adoption?stage=not_started")
    assert has_element?(view, "#people-filter", "Not started: 1 person")
    assert row_ids(view) == ["person-numbers-redacted-user.email"]
    assert has_element?(view, "#stage-redacted-user\\.email", "Not started")

    view |> element("#people-filter-clear") |> render_click()
    assert Enum.sort(row_ids(view)) == all
  end

  test "a stage list has the people without a session in the range", %{conn: conn} do
    prompt("a1", "ana@acme.dev")
    prompt("c1", "cy@acme.dev", 10 * 86_400)

    # cy has no session in the last 7 days, so no row without the filter.
    {:ok, view, _} = live(conn, ~p"/adoption?range=7d")
    assert row_ids(view) == ["person-numbers-ana@acme.dev"]
    assert has_element?(view, "#habit-none-tried", "2")

    view |> element("#habit-none-tried") |> render_click()
    assert has_element?(view, "#people-filter", "Tried: 2 people")
    assert row_ids(view) == ["person-numbers-ana@acme.dev", "person-numbers-cy@acme.dev"]
  end

  test "with teams, the stage count of a team lists the people of that team", %{conn: conn} do
    Geared.AccountsFixtures.team_fixture("web")
    prompt("a1", "ana@acme.dev", 3600, %{"x-geared-team" => "web"})
    prompt("b1", "bo@acme.dev", 3600, %{"x-geared-team" => "api"})

    {:ok, view, _} = live(conn, ~p"/adoption")
    view |> element("#habit-web-tried") |> render_click()
    assert_patch(view, "/adoption?stage=tried&stage_team=web")
    assert has_element?(view, "#people-filter", "web, tried: 1 person")
    assert row_ids(view) == ["person-numbers-ana@acme.dev"]
  end
end
