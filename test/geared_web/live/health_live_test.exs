defmodule GearedWeb.HealthLiveTest do
  use GearedWeb.ConnCase, async: true, group: :rollup_lock

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Ingest, Repo, Rollups}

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
                      attr.("model", "missing-bo-model"),
                      attr.("user.email", "bo@example.com")
                    ]
                  }
                ]
              }
            ]
          }
        ]
      },
      %{"team.name" => "billing"}
    )

    Ingest.hook(
      %{"session_id" => "anon-1", "hook_event_name" => "Stop"},
      %{"x-geared-agent" => "opencode"},
      %{"team.name" => "billing"}
    )

    :ok
  end

  defp unknown_person, do: "tr:not([data-person])"

  test "a member sees only their own row", %{conn: conn} do
    member = user_fixture(email: "mia@example.com", teams: ["platform"])
    {:ok, view, _html} = live(log_in_user(conn, member), ~p"/data-health")

    refute has_element?(view, "#health-delivery li")
    refute has_element?(view, ~s(#health-delivery a[href="/settings/system"]))
    assert has_element?(view, "#health-pricing", "No requests in the sample")
    refute has_element?(view, "#health-pricing", "missing-bo-model")
    assert has_element?(view, "#health-identity", "only sessions for the selected person")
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
             ~s(#{row("pia@example.com")} td[data-signal="otel"][data-state="missing"] a[href="/setup/more#claude-settings"])
           )

    assert has_element?(
             view,
             ~s(#{row("pia@example.com")} td[data-signal="skills"][data-state="unknown"])
           )

    assert has_element?(view, "#summary-otel", "1 of 2 people")
    assert has_element?(view, "#summary-skills", "0 of 1 people")
    assert has_element?(view, "#answer-text", "1 of 2 people send OpenTelemetry and")
  end

  test "an old hook remains in coverage while another agent still sends events", %{conn: conn} do
    for {agent, age} <- [{"claude_code", 8}, {"codex", 1}, {"cursor", 1}] do
      at = DateTime.add(DateTime.utc_now(), -age, :day)

      Ingest.hook(
        %{"session_id" => agent, "hook_event_name" => "Stop"},
        %{
          "x-geared-agent" => agent,
          "x-geared-time" => to_string(DateTime.to_unix(at, :millisecond))
        },
        %{"user.email" => "bo@example.com", "team.name" => "billing"}
      )
    end

    admin = user_fixture(role: "admin")
    {:ok, view, _} = live(log_in_user(conn, admin), ~p"/data-health")
    hook = ~s(#health-delivery [data-channel="hook"])
    otel = ~s(#health-delivery [data-channel="otel"])

    assert has_element?(
             view,
             row("bo@example.com") <> ~s( [data-signal="hook"][data-state="present"])
           )

    assert has_element?(view, hook, "Last event")
    assert has_element?(view, hook <> ~s( a[href="/setup/more#claude-hooks"]))
    refute has_element?(view, hook, "Codex")
    assert has_element?(view, otel <> ~s( a[href="/setup/more#codex-config"]))
    assert has_element?(view, otel <> ~s( a[href="/admin/rollout#cursor"]))
    refute has_element?(view, otel, "OpenCode")

    assert has_element?(view, ~s(#health-delivery a[href="/settings/system"])) ==
             (Application.fetch_env!(:geared, :cloud) == false)

    render_patch(view, ~p"/data-health?team=platform")
    refute has_element?(view, "#health-delivery li")
  end

  test "a pending update keeps the last completed summary time", %{conn: conn} do
    admin = user_fixture(role: "admin")
    {:ok, view, _} = live(log_in_user(conn, admin), ~p"/data-health")

    assert has_element?(view, "#summary-status", "No summary refresh yet")
    assert has_element?(view, "#summary-pending")

    assert Rollups.run() > 0

    refreshed = Calendar.strftime(Rollups.status().refreshed_at, "%b %-d, %H:%M UTC")

    render_patch(view, ~p"/data-health?range=7d")
    assert has_element?(view, "#summary-status time", refreshed)
    refute has_element?(view, "#summary-pending")
    assert has_element?(view, "#health-summaries", "No summaries are pending")

    Rollups.enqueue(["bo-1"])
    render_patch(view, ~p"/data-health?range=30d")
    assert has_element?(view, "#summary-status time", refreshed)
    assert has_element?(view, "#summary-pending")
  end

  test "readiness shows gaps before the queue drains", %{conn: conn} do
    event = Repo.get_by!(Geared.Activity.Event, session_id: "bo-1")
    data = Map.merge(event.data, %{"cost_usd" => 1.0, "cost_estimated" => true})
    Repo.update!(Ecto.Changeset.change(event, data: data))

    admin = user_fixture(role: "admin")
    {:ok, view, _} = live(log_in_user(conn, admin), ~p"/data-health")

    assert has_element?(view, "#health-pricing", "Missing prices for missing-bo-model")
    assert has_element?(view, "#health-summaries", "Some summaries are pending")
    assert has_element?(view, "#health-github", "No linked pull requests")
    assert has_element?(view, "#health-identity", "Some sessions have no person")
  end

  test "the price sample excludes older requests and the page flags a late sync", %{conn: conn} do
    payload = Repo.get_by!(Geared.Activity.Event, session_id: "bo-1").payload_id
    now = DateTime.utc_now(:microsecond)

    request = %{
      payload_id: payload,
      name: "claude_code.api_request",
      kind: "request",
      time: DateTime.add(now, -60),
      attributes: %{},
      data: %{"model" => "claude-sonnet-5"}
    }

    reported = %{request | data: %{"model" => "unlisted", "cost_usd" => 0}}
    Repo.insert_all(Geared.Activity.Event, [reported | List.duplicate(request, 499)])

    Repo.insert!(%Geared.Outcomes.PullRequest{
      url: "https://github.com/example/project/pull/1",
      repo: "example/project",
      number: 1,
      state: "open",
      synced_at: DateTime.add(DateTime.utc_now(:second), -3, :hour)
    })

    admin = user_fixture(role: "admin")
    {:ok, view, _} = live(log_in_user(conn, admin), ~p"/data-health")

    assert has_element?(
             view,
             "#health-pricing",
             "All sampled requests have a reported cost or a model price"
           )

    assert has_element?(view, "#health-pricing", "Checked 500")
    assert has_element?(view, "#health-sync-time", "sync is late")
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
    end
  end

  test "only the owner sees the installation of a personal session as a member", %{conn: conn} do
    id = String.duplicate("ac", 16)
    member = user_fixture(email: "device-owner@example.com", teams: ["platform"])

    for {session, email, host} <- [
          {"own-device", member.email, "work-mac"},
          {"other-device", "bo@example.com", "private-mac"}
        ] do
      Ingest.hook(
        %{"session_id" => session, "hook_event_name" => "Stop"},
        %{
          "x-geared-agent" => "codex",
          "x-geared-device-id" => id,
          "x-geared-client-version" => if(host == "work-mac", do: "1.2.3", else: "4.5.6"),
          "x-geared-hostname" => host,
          "x-geared-time" => to_string(System.os_time(:millisecond) - 60000)
        },
        %{"user.email" => email}
      )
    end

    conn = log_in_user(conn, member)
    {:ok, health, _} = live(conn, ~p"/data-health")
    assert has_element?(health, "#health-devices", "work-mac")
    assert has_element?(health, "#health-devices", "CLI 1.2.3")
    refute has_element?(health, "#health-devices", "CLI 4.5.6")
    refute has_element?(health, "#health-devices", "private-mac")
    {:ok, setup, _} = live(conn, ~p"/setup")
    assert has_element?(setup, "#setup-devices", "work-mac")
    refute has_element?(setup, "#setup-devices", "private-mac")
    refute has_element?(setup, "#setup-devices", "4.5.6")

    {:ok, session, _} = live(conn, ~p"/sessions/own-device")
    assert has_element?(session, "#session-devices", id)
    assert has_element?(session, "#session-devices", "work-mac")
  end

  test "only the matching session supplies telemetry even when installations share a host", %{
    conn: conn
  } do
    paired = String.duplicate("a", 32)
    missing = String.duplicate("b", 32)
    now = System.os_time(:millisecond)

    for {session, id} <- [{"bo-1", paired}, {"other", missing}] do
      Ingest.hook(
        %{"session_id" => session, "hook_event_name" => "Stop"},
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-device-id" => id,
          "x-geared-hostname" => "shared",
          "x-geared-time" => to_string(now - 600_000),
          "x-geared-last-error" => "HTTP 401",
          "x-geared-error-time" => to_string(now - 500_000)
        },
        %{"user.email" => "bo@example.com"}
      )
    end

    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/data-health")
    first = ~s(#health-devices [data-installation="#{paired}"])
    second = ~s(#health-devices [data-installation="#{missing}"])
    assert has_element?(view, first, "Check the ingest token")
    assert has_element?(view, first, "10 min after")
    refute has_element?(view, first <> " a")
    assert has_element?(view, second <> ~s( a[href="/setup/more#claude-settings"]))
  end

  test "a host name alone does not identify a CLI and OpenCode needs no telemetry exporter", %{
    conn: conn
  } do
    Ingest.hook(
      %{"session_id" => "plugin", "hook_event_name" => "Stop"},
      %{"x-geared-agent" => "opencode", "x-geared-hostname" => "shared"}
    )

    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "admin")), ~p"/data-health")
    assert has_element?(view, "#health-devices article", "Host name only")
    refute has_element?(view, "#health-devices article[data-installation]")
    refute has_element?(view, "#health-devices article a")
  end

  test "Setup updates the session finding when a hook without a host arrives", %{conn: conn} do
    member = user_fixture(email: "setup-owner@example.com")
    {:ok, view, _} = live(log_in_user(conn, member), ~p"/setup")
    refute has_element?(view, "#setup-devices article")

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => to_string(System.os_time(:nanosecond) - 60_000_000_000),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    for {key, value} <- [
                          {"session.id", "setup-test"},
                          {"host.name", "desktop"},
                          {"user.email", member.email}
                        ] do
                      %{"key" => key, "value" => %{"stringValue" => value}}
                    end
                }
              ]
            }
          ]
        }
      ]
    })

    send(view.pid, {:ingested, "otel"})
    link = ~s(#setup-devices article a[href="/setup/more#claude-hooks"])
    assert has_element?(view, link)

    Ingest.hook(
      %{"session_id" => "setup-test", "hook_event_name" => "Stop"},
      %{"x-geared-agent" => "claude_code"},
      %{"user.email" => member.email}
    )

    send(view.pid, {:ingested, "hook"})
    assert has_element?(view, "#setup-devices article", "desktop")
    refute has_element?(view, link)
  end

  test "only a CLI older than the bundled version gets an update instruction" do
    Ingest.hook(
      %{"session_id" => "version-check", "hook_event_name" => "Stop"},
      %{
        "x-geared-agent" => "codex",
        "x-geared-device-id" => String.duplicate("c", 32),
        "x-geared-client-version" => "1.9.0"
      }
    )

    now = DateTime.utc_now()

    [device] =
      Geared.Activity.SessionDevices.health(%{
        teams: :all,
        since: DateTime.add(now, -60),
        until: now
      })

    for {bundled, finding} <- [
          {"v1.10.0", "Run geared update"},
          {"1.9.0", "Matches"},
          {"1.8.0", "Newer"},
          {nil, "No bundled CLI"}
        ] do
      panel =
        render_component(&GearedWeb.DeviceDiagnostics.panel/1,
          id: "health-devices",
          devices: [device],
          cli_version: bundled
        )
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()

      assert panel =~ finding
      if bundled != "v1.10.0", do: refute(panel =~ "geared update")
    end
  end
end
