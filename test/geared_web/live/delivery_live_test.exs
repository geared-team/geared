defmodule GearedWeb.DeliveryLiveTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  alias Geared.Activity
  alias Geared.Activity.Event

  defp pull_request(session, agent, repo, number) do
    Geared.Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "#{session}-pr-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => "https://github.com/#{repo}/pull/#{number}"}
      },
      %{"x-geared-agent" => agent, "x-geared-repo" => "git@github.com:#{repo}.git"}
    )
  end

  test "each merged change shows as a dot on the adoption page and on the cost chart", %{
    conn: conn
  } do
    pull_request("c1", "claude_code", "acme/api", 1)
    merged_at = DateTime.add(DateTime.utc_now(:second), -3600)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/1",
      repo: "acme/api",
      number: 1,
      state: "merged",
      opened_at: DateTime.add(merged_at, -3600),
      merged_at: merged_at,
      closed_at: merged_at,
      synced_at: merged_at
    })

    {:ok, view, _html} = live(conn, ~p"/adoption")
    assert has_element?(view, "#merged-lanes-headline", "1 change merged")
    lanes = view |> render() |> LazyHTML.from_fragment()

    # The pull request has no line count yet, so its dot is a ring.
    assert lanes
           |> LazyHTML.query("#chart-merged-lanes circle[style][stroke-width='1.2']")
           |> Enum.count() == 1

    assert has_element?(view, "#chart-merged-lanes-table td", "No person")

    # The session has no priced request, so the cost chart has no dot and says so.
    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(
             view,
             "#chart-change-costs-unpriced",
             "1 merged change has no priced session"
           )

    refute has_element?(view, "#change-costs-headline")
  end

  test "the cost chart names a session with 4 or more pull requests", %{conn: conn} do
    merged_at = DateTime.add(DateTime.utc_now(:second), -3600)
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" =>
                    "#{DateTime.to_unix(merged_at, :nanosecond) - 7_200_000_000_000}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr.("session.id", "s4"),
                    attr.("user.email", "ana@acme.dev"),
                    attr.("request_id", "r-s4"),
                    attr.("model", "model-test"),
                    attr.("cost_usd", "8.0")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    for n <- 1..4 do
      pull_request("s4", "claude_code", "acme/api", n)

      Geared.Fixtures.pull_request!(%{
        url: "https://github.com/acme/api/pull/#{n}",
        repo: "acme/api",
        number: n,
        state: "merged",
        opened_at: DateTime.add(merged_at, -3600),
        merged_at: merged_at,
        closed_at: merged_at,
        synced_at: merged_at
      })
    end

    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(
             view,
             "#change-costs-split",
             "1 session opened 4 or more pull requests each, and 4 of the 4 merged changes came from them."
           )

    titles = view |> element("#chart-change-costs") |> render()
    assert titles =~ "cost of its sessions $2.00, its session has 4 pull requests"

    view |> element("#pr-cost-acme-api-1") |> render_click()
    assert has_element?(view, "#pr-cost-detail h3", "acme/api#1 · $2.00")
    assert has_element?(view, "#pr-cost-detail", "1 of 4 PRs")
    assert has_element?(view, "#pr-cost-detail", "model-test")
    assert has_element?(view, "#pr-cost-detail a[href^='/sessions/s4']", "Session s4")
    view |> element("#close-pr-cost") |> render_click()
    refute has_element?(view, "#pr-cost-detail")
  end

  test "an old link to /outcomes opens /delivery with the same query", %{conn: conn} do
    conn = get(conn, "/outcomes?range=7d&slip=merged&repo=acme%2Fapi")
    assert redirected_to(conn) == "/delivery?range=7d&slip=merged&repo=acme%2Fapi"

    assert build_conn() |> get("/outcomes") |> redirected_to() == "/delivery"
  end

  test "the agent and the repository switch filter the table and its export", %{conn: conn} do
    pull_request("c1", "claude_code", "acme/api", 1)
    pull_request("c2", "claude_code", "acme/web", 2)
    pull_request("x1", "codex", "acme/api", 3)

    {:ok, view, _html} = live(conn, ~p"/delivery")
    assert pull_request_rows(view) == 3

    view |> element("#agent-codex") |> render_click()
    assert_patch(view, "/delivery?agent=codex")
    assert pull_request_rows(view) == 1

    view |> element("#agent-all") |> render_click()
    view |> element("#repo-switch") |> render_change(%{"repo" => "acme/api"})
    assert_patch(view, "/delivery?repo=acme%2Fapi")
    assert pull_request_rows(view) == 2
    assert has_element?(view, "#pull-request-table-export", "Export 2 rows as CSV")

    csv = conn |> get(~p"/export/pull-requests?repo=acme/api") |> response(200)
    assert csv |> String.split("\n", trim: true) |> length() == 3

    view |> element("#repo-switch") |> render_change(%{"repo" => ""})
    assert_patch(view, "/delivery")
    assert pull_request_rows(view) == 3
  end

  test "the PR share reconciles across sessions, agents and models before and after rollup", %{
    conn: conn
  } do
    for {id, agent, model, amount} <- [
          {"one", "claude_code", "first", 10.0},
          {"one", "claude_code", "second", 4.0},
          {"two", "codex", "second", 3.0},
          {"two", "codex", "missing-price", nil}
        ] do
      Activity.insert(Event, [
        %{
          source: "otel",
          source_key: id <> model,
          agent: agent,
          name: "request",
          kind: "request",
          session_id: id,
          time: DateTime.add(DateTime.utc_now(), -3600),
          attributes: %{},
          data: %{"model" => model, "cost_usd" => amount}
        }
      ])
    end

    pull_request("one", "claude_code", "acme/api", 1)
    pull_request("one", "claude_code", "acme/other", 2)
    pull_request("two", "codex", "acme/api", 1)

    for refresh <- [false, true] do
      if refresh, do: Geared.Rollups.refresh(["one", "two"])
      {:ok, view, _} = live(conn, ~p"/delivery?repo=acme%2Fapi")
      view |> element("#pr-cost-acme-api-1") |> render_click()
      assert has_element?(view, "#pr-cost-detail h3", "$10.00")
      assert has_element?(view, "#pr-cost-agent", "$7.00")
      assert has_element?(view, "#pr-cost-agent", "$3.00")
      assert has_element?(view, "#pr-cost-model", "missing-price")
      assert has_element?(view, "#pr-cost-model", "not priced")

      assert length(
               view
               |> element("#pr-cost-model")
               |> render()
               |> LazyHTML.from_fragment()
               |> LazyHTML.query("dd")
               |> Enum.filter(&(LazyHTML.text(&1) == "$5.00"))
             ) == 2

      assert has_element?(view, "#pr-cost-detail", "Unpriced requests: 1")
    end
  end

  test "a member sees the pull requests without sessions", %{conn: conn} do
    pull_request("c1", "claude_code", "acme/api", 1)

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/1",
      repo: "acme/api",
      number: 1,
      state: "open",
      opened_at: DateTime.add(DateTime.utc_now(:second), -3600),
      synced_at: DateTime.utc_now(:second)
    })

    lead = Geared.AccountsFixtures.user_fixture(role: "lead")
    member = Geared.AccountsFixtures.user_fixture(role: "member")

    {:ok, view, _html} = conn |> log_in_user(lead) |> live(~p"/delivery")
    assert has_element?(view, ~s(#pull-request-table a[href="/sessions/c1"]))

    {:ok, view, _html} = build_conn() |> log_in_user(member) |> live(~p"/delivery")
    assert has_element?(view, "#pull-request-table", "acme/api#1")
    refute has_element?(view, ~s(#pull-request-table a[href="/sessions/c1"]))
    render_patch(view, ~p"/delivery?#{[pr_cost: "https://github.com/acme/api/pull/1"]}")
    refute has_element?(view, "#pr-cost-detail")
    refute has_element?(view, "#pr-cost-acme-api-1")
  end

  test "shows the time of the last GitHub sync under the answer", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/delivery")
    refute has_element?(view, "#pull-requests-synced")

    Geared.Fixtures.pull_request!(%{
      url: "https://github.com/acme/api/pull/77",
      repo: "acme/api",
      number: 77,
      state: "open",
      opened_at: DateTime.add(DateTime.utc_now(:second), -86_400),
      synced_at: DateTime.add(DateTime.utc_now(:second), -12 * 60)
    })

    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(
             view,
             "#freshness #pull-requests-synced",
             "Pull requests synced 12 min ago"
           )

    refute has_element?(view, "#pull-requests-synced", "late")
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

    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(view, "#pull-requests", "acme/api#3")
    assert has_element?(view, "#pull-requests", "not synced")
    assert has_element?(view, "#baseline", "No human pull requests")
    # No change reached the main branch, so the answer says why, not "0 changes".
    refute has_element?(view, "#answer-text", "delivered")
    refute has_element?(view, "#answer-change")

    # A pull request without GitHub data is in the open step, not in the
    # merged step.
    {:ok, open, _html} = live(conn, ~p"/delivery?slip=open")
    assert pull_request_rows(open) == 1
    assert has_element?(open, "#pull-request-filters-chips", "Open or not synced")
    {:ok, merged, _html} = live(conn, ~p"/delivery?slip=merged")
    assert pull_request_rows(merged) == 0
  end

  test "shows agent next to human pull requests, and the token cost by issue on the Token cost page",
       %{
         conn: conn
       } do
    fixtures = "test/support/fixtures/github"
    read = &(Path.join(fixtures, &1) |> File.read!() |> JSON.decode!())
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

    Geared.Outcomes.upsert([agent | human])

    {:ok, view, _html} = live(conn, ~p"/delivery?range=all")

    assert has_element?(view, "#baseline", "Human, 2")
    refute has_element?(view, "#issues")

    # The spend by issue moved to the Token cost page, with the same rows.
    {:ok, spend, _html} = live(conn, ~p"/spend?range=all&split=issue")
    render_async(spend, 5_000)

    # Every session has a pull request with an issue key, so no token cost is
    # Unassigned.
    refute has_element?(spend, "#spend-unassigned")
  end

  test "warns when a session reports a commit but sent no hook call", %{conn: conn} do
    Geared.Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.commit.count",
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [
                      %{
                        "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                        "asInt" => "1",
                        "attributes" => [
                          %{"key" => "session.id", "value" => %{"stringValue" => "s1"}}
                        ]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/delivery")

    assert has_element?(view, "#finding-hook-coverage", "1 of 1")
    assert has_element?(view, "#coverage-warning", "Only 0 of 1 Claude Code sessions")
    refute has_element?(view, "#coverage")

    # With the hook commit, the coverage is full, and the line goes.
    Geared.Ingest.hook(
      %{
        "session_id" => "s1",
        "tool_use_id" => "toolu_s1",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:acme/api.git",
        "x-geared-head" => "a07bb86e93222e276ea5f7b40607a5ed925b2f96"
      }
    )

    {:ok, view, _html} = live(conn, ~p"/delivery")
    refute has_element?(view, "#coverage-warning")
    refute has_element?(view, "#finding-hook-coverage")
  end

  test "a merged pull request counts as a delivery, and a direct push does not", %{conn: conn} do
    now = DateTime.utc_now(:second)

    headers = %{
      "x-geared-agent" => "claude_code",
      "x-geared-repo" => "git@github.com:acme/api.git"
    }

    url = "https://github.com/acme/api/pull/7"

    Geared.Ingest.hook(
      %{
        "session_id" => "s1",
        "tool_use_id" => "t1",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      headers
    )

    Geared.Fixtures.pull_request!(%{
      url: url,
      repo: "acme/api",
      number: 7,
      state: "merged",
      opened_at: DateTime.add(now, -7200),
      merged_at: DateTime.add(now, -3600),
      synced_at: now
    })

    Geared.Ingest.hook(
      %{
        "session_id" => "s2",
        "tool_use_id" => "t2",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      headers
    )

    Geared.Repo.insert!(%Geared.Outcomes.DirectDelivery{
      repo: "acme/api",
      sha: "a07bb86e93222e276ea5f7b40607a5ed925b2f96",
      session_id: "s2",
      committed_at: DateTime.add(now, -60),
      synced_at: now
    })

    {:ok, view, _html} = live(conn, ~p"/delivery")
    assert has_element?(view, "#answer-text", "1 AI-assisted PR merged into the main branch.")

    # An old link to the reverted or failed changes opens the pull requests.
    {:ok, view, _html} = live(conn, ~p"/delivery?escaped=1")
    assert has_element?(view, "#pull-request-table", "acme/api#7")
  end
end
