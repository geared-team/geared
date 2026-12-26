defmodule GearedWeb.AttentionLiveTest do
  # The minimum of turns is application config, so these tests do not run
  # at the same time as others.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup context do
    if context[:report] do
      Geared.Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ", [],
        sandbox_subtransaction: false
      )
    end

    at = DateTime.add(DateTime.utc_now(), -3600)

    for {event, offset, extra} <- [
          {"UserPromptSubmit", 0,
           %{
             "prompt_id" => "a-1",
             "prompt_origin" => "human",
             "permission_mode" => "default",
             "own_length" => "20-99",
             "paste_ratio" => "none",
             "paste_estimated" => false,
             "structure" => [],
             "ack" => "none"
           }},
          {"Stop", 600, %{"background_tasks" => 0, "ended_with_question" => false}}
        ] do
      Geared.Ingest.hook(
        Map.merge(
          %{"session_id" => "a", "hook_event_name" => event, "user_email" => "ana@acme.com"},
          extra
        ),
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(at) + offset}",
          "x-geared-team" => "platform"
        }
      )
    end

    :ok
  end

  @tag :report
  test "the page and export use a prepared report only for the same organization window", %{
    conn: conn
  } do
    alias GearedWeb.{AttentionReport, DateRange}

    assert Geared.Rollups.run() == 1
    Geared.Repo.query!("UPDATE session_spans SET ended_at = started_at + interval '10 minutes'")
    Geared.Repo.query!("UPDATE rollup_state SET version = 1, backfill_before = NULL")
    server = start_supervised!({AttentionReport, repo: Geared.Repo})
    :sys.get_state(server)
    range = DateRange.parse(%{}, "30d")
    {:ok, access} = Geared.Accounts.analytics_filters(Geared.Accounts.Scope.open(), %{}, :team)

    refute AttentionReport.cached(range, access)
    Geared.Repo.query!("UPDATE rollup_state SET backfill_before = now()")
    assert Geared.Rollups.upgrade()
    send(server, :refresh)
    :sys.get_state(server)
    refute AttentionReport.cached(range, access)

    assert Geared.Rollups.backfill() == :done
    send(server, :refresh)
    :sys.get_state(server)

    assert %{supervision: [%{person: "ana@acme.com"}] = rows} =
             AttentionReport.cached(range, access)

    assert %{human_hours: hours} = AttentionReport.cached(DateRange.parse(%{}, "7d"), access)
    assert_in_delta hours, 1 / 12, 1.0e-6
    assert {:ok, _, _, ^rows} = GearedWeb.AttentionLive.export(range, access, %{})
    {:ok, view, _} = live(conn, ~p"/attention")
    assert has_element?(view, "#attention-prepared")
    assert has_element?(view, "#attention-total", "0.1 h")

    refute AttentionReport.cached(%{range | back: 1}, access)
    refute AttentionReport.cached(%{range | ends_at: DateTime.add(range.ends_at, 901)}, access)
    refute AttentionReport.cached(range, %{access | teams: ["platform"]})
    refute AttentionReport.cached(range, %{access | agent: "codex"})
    refute AttentionReport.cached(range, %{access | person: "ana@acme.com"})
    refute AttentionReport.cached(range, %{access | visible: ["bo@acme.com"]})
  end

  test "the attention page draws the flow of one turn with the low confidence label", %{
    conn: conn
  } do
    {:ok, view, _html} = live(conn, ~p"/attention")
    assert has_element?(view, "#attention-total", "0.1 h")
    assert has_element?(view, "#attention-low-confidence", "Low confidence: 1 turn")
    assert has_element?(view, "#attention-sankey-table", "Agent running")
    assert has_element?(view, "#attention-band", "0.2 h with a 15-minute limit")
    assert has_element?(view, "#attention-uncapped")
    refute has_element?(view, "#relay-slip")

    Geared.DataCase.min_turns(1)
    {:ok, view, _html} = live(conn, ~p"/attention")
    refute has_element?(view, "#attention-low-confidence")
  end

  test "the approvals link keeps the team filter", %{conn: conn} do
    Geared.AccountsFixtures.team_fixture("platform")
    {:ok, view, _html} = live(conn, ~p"/attention?range=7d&team=platform")
    assert has_element?(view, ~s(#attention-approvals a[href*="team=platform"]))
  end

  test "the answer gives the human time, and a member sees no supervision row", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/attention")

    assert has_element?(
             view,
             "#answer-text",
             "People spent 0.1 h with agents in the last 30 days."
           )

    assert has_element?(view, "#supervision-table a", "ana@acme.com")
    assert conn |> get("/export/supervision") |> response(200) =~ "ana@acme.com,platform"

    member = Geared.AccountsFixtures.user_fixture(email: "bo@acme.com", role: "member")
    {:ok, view, _html} = live(log_in_user(build_conn(), member), ~p"/attention")
    assert has_element?(view, "#answer-text", "0.1 h")
    refute has_element?(view, "#supervision")
    refute render(view) =~ "ana@acme.com"
    assert log_in_user(build_conn(), member) |> get("/export/supervision") |> response(403)
  end
end
