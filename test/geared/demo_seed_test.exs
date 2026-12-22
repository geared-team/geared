Code.require_file("../../priv/repo/seed_session.exs", __DIR__)
Code.require_file("../../priv/repo/seed_pull_request.exs", __DIR__)

defmodule Geared.DemoSeedTest do
  use Geared.DataCase, async: true

  alias Geared.{Ingest, Repo, Rollups, SeedPullRequest, SeedSession}

  test "the stored costs and approvals match the requests and calls of a generated session" do
    :rand.seed(:exsss, {7, 11, 3})
    start = DateTime.new!(Date.add(Date.utc_today(), -1), ~T[08:00:00])

    s =
      SeedSession.build(
        "demo",
        "claude_code",
        "ana@acme.dev",
        start,
        DateTime.add(start, 6, :hour),
        false,
        true
      )

    records = s.requests ++ s.decisions ++ Enum.map(s.calls, & &1.result)
    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]})
    Rollups.refresh(["demo"])

    %{rows: [[requests, spend, approvals]]} =
      Repo.query!(
        "SELECT sum(requests), sum(cost), sum(approvals) FROM session_hours WHERE session_id='demo'"
      )

    assert requests == length(s.requests)
    assert approvals > 0
    assert approvals == length(s.decisions)

    %{rows: [[cost]]} =
      Repo.query!("""
      SELECT sum(2 * input_tokens + 0.1 * cache_read_tokens + 2.5 * cache_creation_tokens + 10 * output_tokens) / 1000000
      FROM session_days WHERE session_id='demo'
      """)

    assert_in_delta spend, Decimal.to_float(cost), 1.0e-9

    assert %{rows: []} =
             Repo.query!("""
             SELECT d.id FROM events d LEFT JOIN events r
               ON r.session_id = d.session_id AND r.kind = 'tool_result'
               AND r.data->>'call_id' = d.data->>'call_id' AND r.time > d.time
               AND r.data->>'tool' = d.data->>'tool' AND r.data->>'command' = d.data->>'command'
             WHERE d.session_id='demo' AND d.kind='tool_decision' AND r.id IS NULL
             """)
  end

  test "a short autonomous session has no human actions and all its work fits in the interval" do
    start = ~U[2026-12-01 23:41:59Z]
    finish = DateTime.add(start, 1080)
    s = SeedSession.build("short", "codex", "ana@acme.dev", start, finish, true, false)
    assert s.turns == []
    assert s.decisions == []

    for log <- s.requests ++ Enum.map(s.calls, & &1.result) do
      at = DateTime.from_unix!(String.to_integer(log["timeUnixNano"]), :nanosecond)
      assert DateTime.after?(at, start) and DateTime.before?(at, finish)
    end
  end

  test "a pull request at the cutoff stays open with its original commits and no future review" do
    now = ~U[2026-12-02 00:00:00Z]

    pr =
      SeedPullRequest.build(
        %{
          team: "growth",
          repo: "acme/web",
          number: 1,
          author: "ana",
          reviewers: ["ana", "eli"],
          opened_at: now,
          commit_shas: ["abc"]
        },
        now
      )

    assert pr.state == "open"
    assert is_nil(pr.first_review_at)
    assert is_nil(pr.closed_at)
    assert pr.commit_shas == ["abc"]
    assert pr.commits_after_open == 0
  end
end
