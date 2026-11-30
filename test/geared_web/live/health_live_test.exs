defmodule GearedWeb.HealthLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.Ingest

  defp row(person), do: ~s(tr[data-person="#{person}"])

  setup do
    user_fixture(email: "pia@example.com", teams: ["platform"])
    user_fixture(email: "bo@example.com", teams: ["billing"])

    # Bo sends OpenTelemetry for billing, and a billing hook session has no person.
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"
    attr = fn k, v -> %{"key" => k, "value" => %{"stringValue" => v}} end

    Ingest.ingest(
      "logs",
      %{
        "resourceLogs" => [
          %{
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => at,
                    "body" => %{"stringValue" => "claude_code.api_request"},
                    "attributes" => [
                      attr.("session.id", "bo-1"),
                      attr.("user.email", "bo@example.com")
                    ]
                  }
                ]
              }
            ]
          }
        ]
      },
      "billing"
    )

    Ingest.hook(
      %{"session_id" => "anon-1", "hook_event_name" => "Stop"},
      %{"x-geared-agent" => "opencode"},
      "billing"
    )

    :ok
  end

  defp unknown_person, do: "tr:not([data-person])"

  test "a member sees only their own row", %{conn: conn} do
    member = user_fixture(email: "mia@example.com", teams: ["platform"])
    {:ok, view, _html} = live(log_in_user(conn, member), ~p"/data-health")

    assert has_element?(view, row("mia@example.com"))
    refute has_element?(view, row("pia@example.com"))
    refute has_element?(view, row("bo@example.com"))
    refute has_element?(view, "#health-people tbody " <> unknown_person())
    assert has_element?(view, "#summary-otel", "0 of 1 people")
  end

  test "a lead sees everyone, without a team", %{conn: conn} do
    lead = user_fixture(email: "lea@example.com", role: "lead")
    {:ok, view, _html} = live(log_in_user(conn, lead), ~p"/data-health")

    assert has_element?(view, row("pia@example.com"))
    assert has_element?(view, row("bo@example.com"))
  end

  test "an admin sees everyone, with missing signals that link the setup", %{conn: conn} do
    admin = user_fixture(role: "admin")
    {:ok, view, _html} = live(log_in_user(conn, admin), ~p"/data-health")

    assert has_element?(
             view,
             ~s(#{row("bo@example.com")} td[data-signal="otel"][data-state="present"])
           )

    assert has_element?(view, "#health-people tbody " <> unknown_person())

    assert has_element?(
             view,
             ~s(#{row("pia@example.com")} td[data-signal="otel"][data-state="missing"] a[href="/setup#claude-settings"])
           )

    assert has_element?(
             view,
             ~s(#{row("pia@example.com")} td[data-signal="skills"][data-state="unknown"])
           )

    assert has_element?(view, "#summary-otel", "1 of 2 people")
    assert has_element?(view, "#summary-skills", "0 of 1 people")
    assert has_element?(view, "#answer-text", "1 of 2 people send OpenTelemetry")
  end

  defp commit_count(session) do
    Ingest.ingest("metrics", %{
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
                          %{"key" => "session.id", "value" => %{"stringValue" => session}}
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
  end

  test "the hook coverage is the coverage of the overview, for a member too" do
    # Two Claude Code sessions count a commit. Only c1 also sends it through the hook.
    commit_count("c1")
    commit_count("c2")

    Ingest.hook(
      %{
        "session_id" => "c1",
        "tool_use_id" => "t1",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-repo" => "git@github.com:acme/api.git"}
    )

    now = DateTime.utc_now()
    filters = %{teams: :all, person: nil, since: DateTime.add(now, -30 * 86_400), until: now}
    assert %{otel_sessions: 2, with_hook: 1} = Geared.Analytics.overview(filters).coverage

    member = user_fixture(email: "mia@example.com")

    for user <- [user_fixture(role: "admin"), member] do
      {:ok, view, _html} = live(log_in_user(build_conn(), user), ~p"/data-health")

      assert has_element?(view, "#hook-coverage-value", "50.0%")
      assert has_element?(view, "#hook-coverage-base", "1 of 2 Claude Code sessions")
      assert has_element?(view, "#answer-text", "1 of 2 Claude Code sessions with a commit")
    end
  end
end
