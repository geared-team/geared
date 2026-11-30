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
    {:ok, view, _html} = live(log_in_user(conn, member), ~p"/health")

    assert has_element?(view, row("mia@example.com"))
    refute has_element?(view, row("pia@example.com"))
    refute has_element?(view, row("bo@example.com"))
    refute has_element?(view, "#health-people tbody " <> unknown_person())
    assert has_element?(view, "#summary-otel", "OpenTelemetry: 0 of 1 people send it.")
  end

  test "a lead sees the people of their teams", %{conn: conn} do
    lead = user_fixture(email: "lea@example.com", role: "lead", teams: ["platform"])
    {:ok, view, _html} = live(log_in_user(conn, lead), ~p"/health")

    assert has_element?(view, row("pia@example.com"))
    refute has_element?(view, row("bo@example.com"))
    refute has_element?(view, "#health-people tbody " <> unknown_person())
    assert has_element?(view, "#summary-otel", "OpenTelemetry: 0 of 2 people send it.")
  end

  test "an admin sees everyone, with missing signals that link the setup", %{conn: conn} do
    admin = user_fixture(role: "admin")
    {:ok, view, _html} = live(log_in_user(conn, admin), ~p"/health")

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

    assert has_element?(view, "#summary-otel", "OpenTelemetry: 1 of 2 people send it.")
    assert has_element?(view, "#summary-skills", "Skill list: 0 of 1 people send it.")
  end
end
