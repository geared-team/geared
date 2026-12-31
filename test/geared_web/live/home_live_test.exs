defmodule GearedWeb.HomeLiveTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  setup do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", "s1"),
                    attr("user.email", "ana@acme.dev"),
                    attr("request_id", "r1"),
                    attr("cost_usd", "2.5")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    :ok
  end

  test "home answers the question, with the four totals and the breakdown", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    # Only OpenTelemetry and no linked pull request: Token cost and Human time still
    # answer, and Delivered names the next step.
    refute has_element?(view, "#answer-text", "$2.50")
    assert has_element?(view, "#answer-text", "Install the hook")
    assert has_element?(view, "#total-spend-value", "$2.50")
    assert has_element?(view, "#totals-how summary", "How are these totals calculated?")

    assert has_element?(
             view,
             "#totals-how #total-spend-metric",
             "Your actual bill can differ"
           )

    assert has_element?(view, "#total-deliveries-value", "0")
    assert has_element?(view, "#total-deliveries-hint", "Install the hook")
    assert has_element?(view, "#total-human_hours")
    assert has_element?(view, "#total-agent_time-value", "No data")
    # A ratio with a base of 0 does not show, and no headline is a dash.
    refute has_element?(view, "#total-deliveries-leverage")
    refute has_element?(view, "#total-spend-cost_per_change")

    for m <- ~w(deliveries spend human_hours),
        do: refute(has_element?(view, "#total-#{m}-value", "–"))

    assert has_element?(view, "#weeks")
    refute has_element?(view, "#connect-first")

    # The money cards moved to the context page.
    refute has_element?(view, "#cost-sankey-type")
    # Teams in the data are not enough: the by-team view waits for an admin.
    refute has_element?(view, "#by-team")
  end

  test "only public Community releases ask for a star on a populated report", %{conn: conn} do
    admin = Geared.AccountsFixtures.user_fixture(role: "admin")
    {:ok, view, _} = live(log_in_user(conn, admin), ~p"/")

    if not Application.fetch_env!(:geared, :cloud) and
         System.get_env("GEARED_PUBLIC_RELEASE") == "true" do
      assert has_element?(view, "#home-github-star[data-user='#{admin.id}'] #dismiss-star")

      assert has_element?(
               view,
               "#home-github-star a[href='https://github.com/geared-team/geared']"
             )
    else
      refute has_element?(view, "#home-github-star")
    end
  end

  unless Application.compile_env(:geared, :cloud) do
    @tag timeout: 240_000
    test "the sample report never asks for a star", %{conn: conn} do
      assert {:ok, :ready} = Geared.Demo.prepare()
      admin = Geared.AccountsFixtures.user_fixture(role: "admin")
      demo = conn |> log_in_user(admin) |> put_session(:demo, true)
      {:ok, view, _} = live(demo, ~p"/")
      assert has_element?(view, "#demo-banner")
      refute has_element?(view, "#connect-first")
      refute has_element?(view, "#home-github-star")
    end
  end

  test "the weeks add the edge day of both periods and show only whole weeks" do
    day = fn d, deliveries ->
      %{
        day: Date.add(~D[2026-11-01], d),
        deliveries: deliveries,
        interactive: deliveries,
        spend: 10.0 * deliveries,
        hours: 1.0
      }
    end

    # 15 days: the period has days 7 to 14, the period before days 0 to 7.
    now = for d <- 7..14, do: day.(d, 2)
    before = for d <- 0..7, do: day.(d, 1)

    # Day 0 is not in a whole week. Day 7 is in both periods: 2 + 1
    # deliveries in 2 hours.
    assert GearedWeb.HomeLive.weeks(now, before) == [
             %{until: ~D[2026-11-08], deliveries: 9, spend: 90.0, human_hours: 8.0},
             %{until: ~D[2026-11-15], deliveries: 14, spend: 140.0, human_hours: 7.0}
           ]
  end

  test "an old review link opens home with the same query", %{conn: conn} do
    assert redirected_to(get(conn, "/review?team=platform")) == "/?team=platform&range=7d"

    assert redirected_to(get(conn, "/review?range=90d")) == "/?range=90d"
  end

  test "the cost answer and the cost flow show the same token cost", %{conn: conn} do
    # Codex reports more cached tokens than input tokens.
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "codex.sse_event"},
                  "attributes" => [
                    attr("conversation.id", "c1"),
                    attr("user.email", "ana@acme.dev"),
                    attr("event.kind", "response.completed"),
                    attr("model", "gpt-5.6-terra"),
                    attr("input_token_count", "1000"),
                    attr("cached_token_count", "51000"),
                    attr("output_token_count", "0")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#total-spend-value", "$2.51")

    {:ok, delivery, _html} = live(conn, ~p"/delivery")
    assert has_element?(delivery, "#delivery-waste", "of $2.51")
  end

  # A session with a human prompt, a turn of `human_seconds` and one merged
  # pull request for each of `sizes` (lines added, 0 deleted), numbered
  # from `first`, at `at`. The session costs `cost` USD.
  defp deliveries(id, first, sizes, at, human_seconds, cost \\ "1") do
    common = [attr("session.id", id), attr("user.email", "#{id}@acme.dev")]
    nanos = &"#{DateTime.to_unix(&1, :nanosecond)}"

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos.(at),
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => common ++ [attr("prompt_length", "40")]
                },
                %{
                  "timeUnixNano" => nanos.(DateTime.add(at, 60)),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", cost)]
                }
              ]
            }
          ]
        }
      ]
    })

    Geared.Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
      "x-geared-agent" => "claude_code",
      "x-geared-time" => "#{DateTime.to_unix(at) + human_seconds}"
    })

    merged_at = at |> DateTime.add(human_seconds + 60) |> DateTime.truncate(:second)

    for {lines, number} <- Enum.with_index(sizes, first) do
      url = "https://github.com/acme/api/pull/#{number}"

      Geared.Ingest.hook(
        %{
          "session_id" => id,
          "tool_use_id" => "t-#{id}-#{number}",
          "tool_input" => %{"command" => "gh pr create --fill"},
          "tool_response" => %{"stdout" => url}
        },
        %{"x-geared-agent" => "claude_code"}
      )

      Geared.Fixtures.pull_request!(%{
        url: url,
        repo: "acme/api",
        number: number,
        state: "merged",
        opened_at: DateTime.add(merged_at, -60),
        merged_at: merged_at,
        closed_at: merged_at,
        synced_at: DateTime.utc_now(:second),
        additions: lines,
        deletions: 0
      })
    end
  end

  test "Leverage and the token cost per merge warn when they got better because the deliveries got smaller",
       %{conn: conn} do
    now = DateTime.utc_now()
    # The data starts before the previous 7 days, so the answers have a change.
    # The warning needs 10 pull requests with line counts in each window.
    deliveries("old", 1, [100], DateTime.add(now, -20 * 86_400), 600)
    deliveries("before", 10, List.duplicate(120, 10), DateTime.add(now, -10 * 86_400), 600, "10")
    deliveries("now-a", 20, List.duplicate(40, 5), DateTime.add(now, -2 * 86_400), 150)
    deliveries("now-b", 30, List.duplicate(50, 5), DateTime.add(now, -86_400), 150)

    {:ok, view, _html} = live(conn, ~p"/?range=7d")

    assert has_element?(view, "#total-deliveries-size", "45 lines")
    assert has_element?(view, "#total-deliveries-size", "↓ 63%")
    assert has_element?(view, "#total-deliveries-size-warning", "The median size fell by 63%")

    assert has_element?(view, "#total-deliveries-lines_merged", "450 lines")
    assert has_element?(view, "#total-deliveries-lines_merged", "↓ 63%")

    assert has_element?(
             view,
             "#total-spend-warning",
             "The median size fell by 63%, so part of the drop in token cost per merge"
           )
  end

  test "Leverage shows deliveries per human hour with 2 decimals", %{conn: conn} do
    deliveries("lev", 40, [10], DateTime.add(DateTime.utc_now(), -86_400), 1800)
    {:ok, _team} = Geared.Accounts.create_team(%{name: "platform"})

    {:ok, view, _html} = live(conn, ~p"/?range=7d")

    assert has_element?(view, "#total-deliveries-leverage", "12.00 / h")
    assert has_element?(view, "#by-team-platform", "12.00")

    # The band loads after the page. The turn of 1,800 s has no action after
    # its prompt: 900 s at 15 minutes, 1,800 s at 30 minutes.
    render_async(view, 5_000)

    assert has_element?(
             view,
             "#total-human_hours-band",
             "0.3 h at 15 minutes and 0.5 h at 30 minutes"
           )

    assert has_element?(
             view,
             "#total-deliveries-leverage-band",
             "4.00 / h at 15 minutes and 2.00 / h at 30 minutes"
           )

    {:ok, people, _html} = live(conn, ~p"/adoption?range=7d&outcomes=1")
    assert has_element?(people, "#person-numbers-lev\\@acme\\.dev", "12.00 / h")

    {:ok, person, _html} = live(conn, ~p"/people/lev@acme.dev?range=7d&outcomes=1")
    assert has_element?(person, "#ratio-leverage-value", "12.00 / h")
  end

  test "a trim link keeps the range, the team and the person of the page", %{conn: conn} do
    records =
      for i <- 1..30 do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" => [
            attr("session.id", "s1"),
            attr("user.email", "ana@acme.dev"),
            attr("tool_name", "WebFetch"),
            attr("tool_use_id", "w#{i}"),
            attr("success", if(i <= 6, do: "false", else: "true"))
          ]
        }
      end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })

    Geared.AccountsFixtures.team_fixture("platform")
    {:ok, team, _html} = live(conn, ~p"/?range=30d&team=platform")

    assert has_element?(
             team,
             ~s(#finding-tool-WebFetch > a[href="/tool-failures?range=30d&team=platform&tool=WebFetch"])
           )

    {:ok, person, _html} = live(conn, ~p"/people/ana@acme.dev?range=30d")

    # The failures page filters by person, so the link keeps the person.
    assert has_element?(
             person,
             ~s(#finding-tool-WebFetch > a[href="/tool-failures?range=30d&person=ana%40acme.dev&tool=WebFetch"])
           )
  end

  test "a custom range of days shows only the data of those days", %{conn: conn} do
    today = Date.to_iso8601(Date.utc_today())
    yesterday = Date.utc_today() |> Date.add(-1) |> Date.to_iso8601()
    Geared.AccountsFixtures.team_fixture("platform")

    {:ok, view, _html} = live(conn, ~p"/?#{%{from: yesterday, to: yesterday, team: "platform"}}")
    refute has_element?(view, "#total-spend-value", "$2.50")
    refute has_element?(view, "#home-github-star")
    assert has_element?(view, ~s(#date-range[data-custom="true"]))
    refute has_element?(view, ~s(#range-30d[aria-current]))

    # The team pills keep the custom range.
    assert has_element?(view, ~s(a[href*="from=#{yesterday}"]), "All teams")

    {:ok, view, _html} = live(conn, ~p"/?#{%{from: yesterday, to: today}}")
    assert has_element?(view, "#total-spend-value", "$2.50")
  end

  test "the outcome opens the same filtered spend and exports only its sessions", %{conn: conn} do
    Geared.AccountsFixtures.team_fixture("platform")
    {:ok, home, _} = live(conn, ~p"/?range=7d&team=platform")
    assert has_element?(home, "#outcome-no_commit_other", "$2.50")
    refute has_element?(home, "#outcome-merged a")

    {:error, {:live_redirect, %{to: path}}} =
      home |> element("#outcome-no_commit_other a") |> render_click()

    query = URI.decode_query(URI.parse(path).query)
    assert %{"range" => "7d", "team" => "platform", "kind" => "no_commit_other"} = query
    {:ok, drill, _} = live(conn, path)
    assert has_element?(drill, "#waste-s1", "$2.50")
    assert has_element?(drill, ~s(#waste-table-export[href^="/export/outcomes?"]))
    assert conn |> get(~p"/export/outcomes?#{query}") |> response(200) =~ "s1"

    refute conn |> get(~p"/export/outcomes?#{Map.put(query, "kind", "merged")}") |> response(200) =~
             "s1"
  end

  test "the waste on the delivery page links to its sessions", %{conn: conn} do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond)}",
                  "body" => %{"stringValue" => "claude_code.tool_result"},
                  "attributes" => [
                    attr("session.id", "s1"),
                    attr("tool_name", "Edit"),
                    attr("success", "true"),
                    attr("tool_use_id", "t1")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, view, _html} = live(conn, ~p"/delivery")
    assert has_element?(view, "#delivery-waste", "$2.50")

    href =
      view
      |> element(~s(#delivery-waste-link[href^="/waste?"]))
      |> render()
      |> then(&Regex.run(~r/href="([^"]+)"/, &1))
      |> List.last()

    {:ok, waste, _html} = live(conn, String.replace(href, "&amp;", "&"))
    assert has_element?(waste, "#waste-s1", "$2.50")
  end

  test "without agent data, home points to the setup page", %{conn: conn} do
    Geared.Repo.delete_all(Geared.Activity.Event)
    {:ok, view, _html} = live(conn, ~p"/")
    refute has_element?(view, "#home-github-star")
    assert has_element?(view, ~s(#connect-first a[href="/setup"]))
    assert has_element?(view, ~s(#home-rollout[href="/admin/rollout#rollout"]))

    member = Geared.AccountsFixtures.user_fixture(role: "member")
    {:ok, personal, _} = live(log_in_user(build_conn(), member), ~p"/")
    assert has_element?(personal, ~s(#connect-first a[href="/setup"]))
    refute has_element?(personal, "#home-rollout")
  end

  test "a person without agent sessions is asked to connect their laptop", %{conn: conn} do
    bo = Geared.AccountsFixtures.user_fixture(role: "member", email: "bo@acme.dev")
    {:ok, view, _html} = live(log_in_user(conn, bo), ~p"/")
    assert has_element?(view, ~s(#connect-me a[href="/setup"]))
    refute has_element?(view, "#connect-first")

    ana = Geared.AccountsFixtures.user_fixture(role: "member", email: "ana@acme.dev")
    {:ok, view, _html} = live(log_in_user(build_conn(), ana), ~p"/")
    refute has_element?(view, "#connect-me")
  end

  test "people link to a page for each person with their coaching summary", %{conn: conn} do
    {:ok, people, _html} = live(conn, ~p"/adoption")
    assert has_element?(people, ~s(a[href^="/people/ana"]))

    {:ok, person, _html} = live(conn, ~p"/people/ana@acme.dev?outcomes=1")
    assert has_element?(person, "#total-spend-value", "$2.50")
    assert has_element?(person, "#ratio-cost_per_change-value", "–")
    assert has_element?(person, "#trim")
    refute has_element?(person, "#waterfall")
    refute has_element?(person, "#flow")

    {:ok, context, _html} = live(conn, ~p"/context?person=ana@acme.dev")
    assert has_element?(context, "#by-type")
  end
end
