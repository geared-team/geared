defmodule GearedWeb.PersonPageTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One interactive Claude Code session of ana an hour ago: a human prompt,
  # a run of the review skill, a Bash call that failed, a Read call that
  # worked, and a session start that lists the review and deploy skills.
  setup do
    at = DateTime.utc_now() |> DateTime.add(-3600) |> DateTime.truncate(:second)
    common = [attr("session.id", "s1"), attr("user.email", "ana@acme.dev")]

    event = fn offset, name, attrs ->
      %{
        "timeUnixNano" => nanos(DateTime.add(at, offset)),
        "body" => %{"stringValue" => "claude_code." <> name},
        "attributes" => common ++ attrs
      }
    end

    tool = fn offset, name, success ->
      event.(offset, "tool_result", [
        attr("tool_name", name),
        attr("tool_use_id", "t#{offset}"),
        attr("success", success)
      ])
    end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => []},
          "scopeLogs" => [
            %{
              "logRecords" => [
                event.(0, "user_prompt", [attr("prompt_length", "40")]),
                event.(10, "skill_activated", [attr("skill.name", "review")]),
                tool.(20, "Bash", "false"),
                tool.(30, "Read", "true"),
                event.(40, "api_request", [attr("request_id", "r1"), attr("cost_usd", 1.0)])
              ]
            }
          ]
        }
      ]
    })

    headers = %{"x-geared-agent" => "claude_code"}

    Ingest.hook(
      %{
        "session_id" => "s1",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "skills" => [
            %{"name" => "review", "scope" => "project"},
            %{"name" => "deploy", "scope" => "personal"}
          ]
        }
      },
      Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at)}")
    )

    Ingest.hook(
      %{"session_id" => "s1", "hook_event_name" => "Stop"},
      Map.put(headers, "x-geared-time", "#{DateTime.to_unix(at) + 600}")
    )

    :ok
  end

  test "the person page opens with the stage and lists skills and where the person gets stuck",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/people/ana@acme.dev")

    assert view
           |> element("#answer-text")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.text() =~
             ~r/^\s*Ana is in the tried stage, with 1 active day in the last 28 days\./

    # deploy is installed and did not run. review ran.
    assert has_element?(view, "#skill-deploy-unused", "Not used")
    assert has_element?(view, "#skill-review", "Ran in 1 session")
    refute has_element?(view, "#skill-review-unused")

    assert has_element?(view, "#stuck-0", "Tool failures: 1 of 2 calls (50%). Most: Bash 1")
    assert has_element?(view, "#stuck-1", "Approvals by hand: 0")
    assert has_element?(view, "#stuck-2", "Interrupts: 0 of 1 turns")
    assert has_element?(view, ~s(#stuck-tool-Bash[href*="tool=Bash"][href*="person=ana"]))

    assert has_element?(view, "#person-copy")
    markdown = view |> element("#person-markdown") |> render()
    assert markdown =~ "- deploy: Not used"
    assert markdown =~ "Tool failures: 1 of 2 calls"
  end

  test "the sessions by repository link each repository to its sessions and show the changes of the person",
       %{conn: conn} do
    at = DateTime.utc_now() |> DateTime.add(-3000) |> DateTime.truncate(:second)

    Ingest.hook(
      %{
        "session_id" => "s1",
        "tool_use_id" => "toolu_commit",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-repo" => "git@github.com:acme/web.git",
        "x-geared-head" => "a07bb86e93222e276ea5f7b40607a5ed925b2f96",
        "x-geared-time" => "#{DateTime.to_unix(at, :millisecond)}"
      }
    )

    Geared.Repo.insert!(%Geared.Annotations.Annotation{
      at: DateTime.add(at, -86_400),
      title: "Pair with bo",
      person: "ana@acme.dev"
    })

    Geared.Repo.insert!(%Geared.Annotations.Annotation{
      at: DateTime.add(at, -86_400),
      title: "Coach eli",
      person: "eli@acme.dev"
    })

    {:ok, view, _} = live(conn, ~p"/people/ana@acme.dev?agent=claude_code")

    # The link keeps the filters of the page, so the list matches the dots.
    assert has_element?(
             view,
             ~s(#repos-chart a[href*="repo=acme%2Fweb"][href*="person=ana%40acme.dev"][href*="agent=claude_code"]),
             "acme/web"
           )

    refute has_element?(view, "#repos-chart", "No repository")
    assert has_element?(view, "#repos-chart .marker")
    assert render(view) =~ "Change: Pair with bo"
    refute render(view) =~ "Coach eli"
  end

  test "the ratios next to the median and their lines in Copy as text show only with the switch",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/people/ana@acme.dev?range=7d")
    assert has_element?(view, ~s(#outcomes-switch[aria-checked="false"][href*="outcomes=1"]))
    refute has_element?(view, "#ratios")
    refute has_element?(view, "#practices")
    markdown = view |> element("#person-markdown") |> render()
    assert markdown =~ "- #{GearedWeb.Metrics.name(:spend)}:"
    refute markdown =~ GearedWeb.Metrics.name(:leverage)

    {:ok, view, _} = live(conn, ~p"/people/ana@acme.dev?range=7d&outcomes=1")
    assert has_element?(view, ~s(#outcomes-switch[aria-checked="true"]))
    refute has_element?(view, ~s(#outcomes-switch[href*="outcomes"]))
    assert has_element?(view, "#ratio-leverage")
    assert has_element?(view, "#practice-plan")
    markdown = view |> element("#person-markdown") |> render()
    assert markdown =~ "- #{GearedWeb.Metrics.name(:leverage)}:"
    assert markdown =~ "outcomes=1"
  end

  test "the stage answer names the window of a past range", %{conn: conn} do
    at = DateTime.to_unix(DateTime.utc_now()) - 2 * 86_400

    for {event, offset} <- [{"UserPromptSubmit", 0}, {"Stop", 600}] do
      Ingest.hook(
        %{"session_id" => "b1", "hook_event_name" => event, "user_email" => "bo@acme.dev"},
        %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{at + offset}"}
      )
    end

    to = Date.add(Date.utc_today(), -1)
    range = %{from: Date.to_iso8601(Date.add(to, -6)), to: Date.to_iso8601(to)}
    {:ok, view, _} = live(conn, ~p"/people/bo@acme.dev?#{range}")

    assert has_element?(
             view,
             "#answer-text",
             "Bo is in the tried stage, with 1 active day in the 28 days to #{Calendar.strftime(to, "%b %-d")}."
           )
  end
end
