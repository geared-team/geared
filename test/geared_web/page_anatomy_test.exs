defmodule GearedWeb.PageAnatomyTest do
  @moduledoc """
  "How we know it works" in `docs/archive/vision.md`: every page in the navigation
  and every drill page that a number opens has an answer line and a
  freshness line (the page anatomy), and no page uses the old names of the
  ratios or the jargon words that the persona review found (rule 10). When the data stops more
  than 48 weekday hours ago, every answer starts with "No data since"
  (`GearedWeb.PageAnswer.no_data_since/1`). The pages come from the
  navigation itself (`GearedWeb.Layouts.answer_paths/1`), so a new page is
  in the test without a change here.
  """

  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Ecto.Query
  import Geared.Fixtures

  alias Geared.AccountsFixtures

  @old_names ~r/\b(Leverage|Slip|Escape rate|Steering|Relaying|Relay share|Keyboard|Agents waiting|Supervision load|Turn classes|Housekeeping|Fingerprint|Context read again|Parallel median|Parallel peak)\b/i

  # Five weeks of work for two teams with merged agent pull requests, the
  # Claude Code and Codex payloads with tool calls and approvals, and a
  # marked change, so every card has rows.
  setup do
    anchor = Geared.Analytics.TeamWeeks.anchor(DateTime.add(DateTime.utc_now(), -5 * 7 * 86_400))
    for team <- ~w(platform mobile), week <- 0..4, do: week_of_work(team, week, 2, anchor)
    for name <- ~w(claude_logs codex_logs), do: Geared.Ingest.ingest("logs", otlp(name))
    for name <- ~w(claude_metrics codex_metrics), do: Geared.Ingest.ingest("metrics", otlp(name))
    AccountsFixtures.team_fixture("platform")

    Geared.Repo.insert!(%Geared.Annotations.Annotation{
      at: DateTime.add(anchor, 2 * 7 * 86_400),
      title: "New CI runners"
    })

    admin = AccountsFixtures.user_fixture(role: "admin")
    %{admin: admin, conn: log_in_user(build_conn(), admin)}
  end

  test "every page in the navigation has an answer, a freshness line and no old names",
       %{conn: conn, admin: admin} do
    # A full week includes more than 48 weekday hours on every test day.
    Geared.Repo.query!("UPDATE events SET time = time - interval '7 days'")
    assert GearedWeb.Freshness.stopped(GearedWeb.Freshness.events(), DateTime.utc_now())

    assert all_problems(conn, admin, true) == []
  end

  test "with data up to now, no answer starts with \"No data since\"", %{conn: conn, admin: admin} do
    # The freshness of a view comes from its own newest event, so the
    # person of the person page sends the fresh event.
    person =
      Geared.Repo.one(
        from f in Geared.Activity.SessionFacts, where: not is_nil(f.person), select: max(f.person)
      )

    Geared.Ingest.hook(
      %{"session_id" => "fresh", "hook_event_name" => "Stop", "user_email" => person},
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.utc_now())}"
      }
    )

    assert all_problems(conn, admin, false) == []
  end

  # All problems of all pages, so one run shows every page to fix.
  defp all_problems(conn, admin, stopped?) do
    paths = GearedWeb.Layouts.answer_paths(Geared.Accounts.scope_for(admin))
    # The tree has pages in every group, so the list is not empty by mistake.
    assert "/" in paths and "/spend" in paths and "/data-health" in paths
    refute "/setup" in paths

    for path <- paths ++ drill_paths(),
        problem <- problems(conn, path, stopped?),
        do: "#{path}: #{problem}"
  end

  # The pages that a number opens. They are not in the navigation, but a
  # reader lands on them from a page that is.
  defp drill_paths do
    session = Geared.Repo.one(from e in Geared.Activity.Event, select: max(e.session_id))

    person =
      Geared.Repo.one(
        from f in Geared.Activity.SessionFacts,
          where: not is_nil(f.person),
          select: max(f.person)
      )

    [
      "/waste",
      "/tool-failures",
      "/sessions/#{session}",
      "/people/#{URI.encode(person)}"
    ]
  end

  defp problems(conn, path, stopped?) do
    {:ok, view, _html} = live(conn, path)
    render_async(view, 10_000)
    doc = view |> render() |> LazyHTML.from_fragment()
    old_names = Regex.scan(@old_names, LazyHTML.text(doc)) |> Enum.map(&hd/1) |> Enum.uniq()
    answer = text(doc, "#answer-text")

    [
      answer == "" && "no answer line",
      text(doc, "#freshness, #range-status #data-until") == "" && "no freshness line",
      old_names != [] && "says #{Enum.join(old_names, ", ")}",
      # A session page describes one session, not a window of the data.
      (windowed?(path) and String.starts_with?(answer, "No data since") != stopped?) &&
        "the answer starts with #{inspect(String.slice(answer, 0, 30))}"
    ]
    |> Enum.filter(& &1)
  end

  defp windowed?(path), do: not String.starts_with?(path, "/sessions/")

  defp text(doc, selector),
    do: doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()
end
