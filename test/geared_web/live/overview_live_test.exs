defmodule GearedWeb.OverviewLiveTest do
  use GearedWeb.ConnCase, async: true

  @moduletag :pull_requests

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

  test "the overview answers the three questions and draws the maps", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#ratio")
    assert has_element?(view, "#friction", "$2.50")
    assert has_element?(view, "#slip")
    assert has_element?(view, "#leverage-map")
    assert has_element?(view, "#cost-sankey-type")
    refute has_element?(view, "#connect-first")
  end

  test "the cost answer and the cost flow show the same spend", %{conn: conn} do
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

    assert has_element?(view, "#friction", "$2.51")
    assert has_element?(view, "#cost-waste", "of $2.51")
  end

  # A session with a human prompt, a turn of `human_seconds` and one merged
  # pull request for each of `sizes` (lines added, 0 deleted), numbered
  # from `first`, at `at`.
  defp deliveries(id, first, sizes, at, human_seconds) do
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
                  "attributes" => common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", "1")]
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

  test "Leverage warns when it rose because the deliveries got smaller", %{conn: conn} do
    now = DateTime.utc_now()
    # The data starts before the previous 7 days, so the answers have a change.
    # The warning needs 10 pull requests with line counts in each window.
    deliveries("old", 1, [100], DateTime.add(now, -20 * 86_400), 600)
    deliveries("before", 10, List.duplicate(120, 10), DateTime.add(now, -10 * 86_400), 600)
    deliveries("now-a", 20, List.duplicate(40, 5), DateTime.add(now, -2 * 86_400), 150)
    deliveries("now-b", 30, List.duplicate(50, 5), DateTime.add(now, -86_400), 150)

    {:ok, view, _html} = live(conn, ~p"/?range=7d")

    assert has_element?(view, "#ratio-size", "45 lines")
    assert has_element?(view, "#ratio-size", "↓ 63%")
    assert has_element?(view, "#ratio-size-warning", "The median size fell by 63%")
  end

  test "Leverage shows deliveries per human hour with 2 decimals", %{conn: conn} do
    deliveries("lev", 40, [10], DateTime.add(DateTime.utc_now(), -86_400), 1800)

    {:ok, view, _html} = live(conn, ~p"/?range=7d")

    assert has_element?(view, "#ratio", "4.00 / h")
    assert has_element?(view, "#by-team-platform", "4.00")

    {:ok, people, _html} = live(conn, ~p"/people?range=7d")
    assert has_element?(people, "#person-numbers-lev\\@acme\\.dev", "4.00 / h")

    {:ok, person, _html} = live(conn, ~p"/people/lev@acme.dev?range=7d")
    assert has_element?(person, "#ratio", "4.00 / h")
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

    {:ok, view, _html} = live(conn, ~p"/?#{%{from: yesterday, to: yesterday, team: "platform"}}")
    refute has_element?(view, "#friction", "$2.50")
    assert has_element?(view, ~s(#date-range[data-custom="true"]))
    refute has_element?(view, ~s(#range-30d[aria-current]))

    # The team pills keep the custom range.
    assert has_element?(view, ~s(a[href*="from=#{yesterday}"]), "All teams")

    {:ok, view, _html} = live(conn, ~p"/?#{%{from: yesterday, to: today}}")
    assert has_element?(view, "#friction", "$2.50")
  end

  test "a waste node of the cost flow links to its sessions", %{conn: conn} do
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

    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#cost-waste", "$2.50")

    href =
      view
      |> element(~s(#cost-sankey-type-table a[href^="/waste?"]))
      |> render()
      |> then(&Regex.run(~r/href="([^"]+)"/, &1))
      |> List.last()

    {:ok, waste, _html} = live(conn, String.replace(href, "&amp;", "&"))
    assert has_element?(waste, "#waste-s1", "$2.50")

    # The waterfall step of the same waste goes to the same list.
    assert has_element?(
             view,
             ~s(#spend-waterfall-no_commit_code a[href="#{String.replace(href, "&amp;", "&")}"])
           )
  end

  test "without agent data, the overview points to the setup page", %{conn: conn} do
    Geared.Repo.delete_all(Geared.Activity.Event)
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, ~s(#connect-first a[href="/setup"]))
  end

  test "people link to a page for each person with their loom", %{conn: conn} do
    {:ok, people, _html} = live(conn, ~p"/people")
    assert has_element?(people, "#session-loom")
    assert has_element?(people, ~s(a[href^="/people/ana"]))

    {:ok, person, _html} = live(conn, ~p"/people/ana@acme.dev")
    assert has_element?(person, "#person-loom")
    assert has_element?(person, "#friction", "$2.50")
    assert has_element?(person, "#trim")
    assert has_element?(person, "#attention")
    assert has_element?(person, "#leverage-map")

    {:ok, context, _html} = live(conn, ~p"/context?person=ana@acme.dev")
    assert has_element?(context, "#by-type")
  end
end
