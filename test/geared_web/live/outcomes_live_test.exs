defmodule GearedWeb.OutcomesLiveTest do
  use GearedWeb.ConnCase, async: true

  @moduletag :pull_requests

  import Phoenix.LiveViewTest
  alias Geared.Activity
  alias Geared.Activity.Event

  test "shows the time of the last GitHub sync next to the button", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/outcomes")
    refute has_element?(view, "#last-sync")

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/77",
      repo: "acme/api",
      number: 77,
      state: "open",
      opened_at: DateTime.add(DateTime.utc_now(:second), -86_400),
      synced_at: DateTime.add(DateTime.utc_now(:second), -12 * 60)
    })

    {:ok, view, _html} = live(conn, ~p"/outcomes")
    assert has_element?(view, "#last-sync", "Pull requests synced 12 min ago")
    refute has_element?(view, "#last-sync", "late")
  end

  test "shows a linked pull request that has no GitHub data yet", %{conn: conn} do
    Activity.insert(Event, [
      %{
        source: "import",
        source_key: "pr:test",
        agent: "codex",
        name: "test",
        kind: "pull_request",
        session_id: "s1",
        time: DateTime.utc_now(),
        data: %{
          "url" => "https://github.com/acme/api/pull/3",
          "repo" => "acme/api",
          "number" => 3
        },
        attributes: %{}
      }
    ])

    {:ok, view, _html} = live(conn, ~p"/outcomes")

    assert has_element?(view, "#pull-requests", "acme/api#3")
    assert has_element?(view, "#pull-requests", "not synced")
    assert has_element?(view, "#stat-merge-rate", "–")
    assert has_element?(view, "#baseline", "No human pull requests")
    assert has_element?(view, "#slip-sankey-count")
    assert has_element?(view, "#slip-escapes", "0 merged")
  end

  test "shows agent next to human pull requests, the signals and the spend by issue", %{
    conn: conn
  } do
    fixtures = "test/support/fixtures/github"
    read = &(Path.join(fixtures, &1) |> File.read!() |> Jason.decode!())
    pulls = read.("nx_pulls.json")

    Geared.Ingest.hook(
      %{
        "session_id" => "s1",
        "tool_use_id" => "t1",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/elixir-nx/nx/pull/1904"}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    agent =
      Geared.Outcomes.pull_request_attrs(
        "https://github.com/elixir-nx/nx/pull/1904",
        "elixir-nx/nx",
        "agent",
        %{
          pr: read.("nx_pr_1904.json"),
          commits: read.("nx_pr_1904_commits.json"),
          reviews: read.("nx_pr_1904_reviews.json"),
          files: read.("nx_pr_1904_files.json"),
          check_runs: read.("nx_head_check_runs.json")["check_runs"]
        }
      )

    human =
      for n <- [1905, 1906] do
        pr = Enum.find(pulls, &(&1["number"] == n))
        empty = %{pr: pr, commits: [], reviews: [], files: [], check_runs: []}
        Geared.Outcomes.pull_request_attrs(pr["html_url"], "elixir-nx/nx", "human", empty)
      end

    Geared.Fixtures.lock_pull_requests()

    Geared.Outcomes.upsert([agent | human])

    {:ok, view, _html} = live(conn, ~p"/outcomes?range=all")

    assert has_element?(view, "#baseline", "Human, 2")
    assert has_element?(view, "#verification", "CI failed before the merge")
    assert has_element?(view, "#issues", "No issue key")

    # One merged pull request has no cost, so it is listed.
    assert has_element?(view, "#quadrant-listed", "Claude Code (1)")
    view |> element("#quadrant-by-repository") |> render_click()
    assert has_element?(view, "#quadrant-listed", "elixir-nx/nx (1)")
    view |> element("#quadrant-by-model") |> render_click()
    assert has_element?(view, ~s(#quadrant-by-model[aria-pressed="true"]))
  end
end
