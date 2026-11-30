defmodule GearedWeb.SkillsLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # A Claude Code session of `email` in team design that lists `installed` and
  # runs `ran`.
  defp session(id, email, installed, ran) do
    at = DateTime.add(DateTime.utc_now(), -3600)
    common = [attr("session.id", id), attr("user.email", email)]

    records =
      [
        %{
          "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" => common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", "1")]
        }
      ] ++
        for name <- ran do
          %{
            "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
            "body" => %{"stringValue" => "claude_code.skill_activated"},
            "attributes" => common ++ [attr("skill.name", name)]
          }
        end

    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "design")]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })

    Geared.Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "skills" => Enum.map(installed, &%{"name" => &1, "scope" => "project"})
        }
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => "design",
        "x-geared-time" => "#{DateTime.to_unix(at)}"
      }
    )
  end

  setup do
    session("w1", "wren@acme.com", ["review", "deploy"], ["review"])
    session("w2", "walt@acme.com", ["review"], ["triage"])
    :ok
  end

  test "shows adoption, installed and used, and each person to a lead" do
    lead = user_fixture(role: "lead", teams: ["design"])
    {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/skills")

    assert has_element?(view, "#adoption-grid td", "review")
    assert has_element?(view, "#installed-deploy", "Not used")
    assert has_element?(view, "#installed-triage", "Not in a list")
    assert has_element?(view, "#impact-review-cost", "Too few sessions")
    assert has_element?(view, "#verdict-deploy", "Not used")
    assert has_element?(view, "#verdict-review", "Too few sessions")
    assert has_element?(view, "#overhead-review", "Not collected")
    assert has_element?(view, "#spend-review", "Not collected")
    assert has_element?(view, "#person-wren\\@acme\\.com")
    assert has_element?(view, "#person-walt\\@acme\\.com")
  end

  test "a member sees only their own skills" do
    member = user_fixture(email: "wren@acme.com", role: "member", teams: ["design"])
    {:ok, view, _} = live(log_in_user(build_conn(), member), ~p"/skills")

    assert has_element?(view, "#skills-people", "Your skills")
    assert has_element?(view, "#person-wren\\@acme\\.com", "deploy")
    refute has_element?(view, "#person-walt\\@acme\\.com")
    refute render(view) =~ "walt"
  end
end
