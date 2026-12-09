defmodule Geared.Analytics.TrimTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.{Analytics, Ingest}
  alias Geared.Analytics.Trim

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp tool_results(tool, calls, failures) do
    records =
      for i <- 1..calls do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" => [
            attr("session.id", "s1"),
            attr("tool_name", tool),
            attr("tool_use_id", "#{tool}-#{i}"),
            attr("success", if(i <= failures, do: "false", else: "true"))
          ]
        }
      end

    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]})
  end

  test "reports a tool that fails often, only with enough calls" do
    tool_results("WebFetch", 30, 6)
    tool_results("Read", 5, 3)

    filters = %{
      since: DateTime.add(DateTime.utc_now(), -3600),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil
    }

    findings = Analytics.findings(filters)
    ids = Enum.map(findings, & &1.id)

    assert "tool-WebFetch" in ids
    refute "tool-Read" in ids

    # The finding opens the failures of the tool by error kind.
    assert %{link: "/tool-failures?range=all&tool=WebFetch"} =
             Enum.find(findings, &(&1.id == "tool-WebFetch"))
  end

  defp small_opus_session(id) do
    record = %{
      "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
      "body" => %{"stringValue" => "claude_code.api_request"},
      "attributes" =>
        [
          {"session.id", id},
          {"request_id", "trim-#{id}"},
          {"model", "claude-opus-5-5"},
          {"output_tokens", "15000"},
          {"cache_read_tokens", "1000000"}
        ]
        |> Enum.map(fn {k, v} -> attr(k, v) end)
    }

    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => [record]}]}]})
  end

  test "reports a savings rule only with 5 sessions and $1, with a link for the period" do
    now = DateTime.utc_now()
    filters = %{since: DateTime.add(now, -7 * 86_400), until: now, teams: :all, agent: nil}

    # Each session on Opus: 1,000,000 x $0.20 + 15,000 x $20 = $0.50 per
    # million. On Sonnet: 1,000,000 x $0.10 + 15,000 x $10 = $0.25. Four
    # sessions save $1.00, but four sessions are too few.
    for i <- 1..4, do: small_opus_session("m#{i}")
    refute Enum.find(Analytics.findings(filters), &(&1.id == "savings-model"))

    small_opus_session("m5")
    finding = Enum.find(Analytics.findings(filters), &(&1.id == "savings-model"))

    assert_in_delta finding.savings.usd, 1.25, 1.0e-9
    assert finding.savings.link == "/context?range=7d#savings-model"
  end

  # `n` approvals by hand of `tool`, each with its own call.
  defp approvals(tool, n, email \\ "s1@acme.dev") do
    records =
      for i <- 1..n do
        %{
          "timeUnixNano" => "#{System.os_time(:nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_decision"},
          "attributes" => [
            attr("session.id", "s1"),
            attr("user.email", email),
            attr("tool_name", tool),
            attr("decision", "accept"),
            attr("source", "user_temporary"),
            attr("tool_use_id", "#{tool}-ok-#{i}")
          ]
        }
      end

    Ingest.ingest("logs", %{"resourceLogs" => [%{"scopeLogs" => [%{"logRecords" => records}]}]})
  end

  test "an allow rule opens the permissions page, and for a person the sessions of the approvals" do
    approvals("Edit", 6, "ana@acme.dev")

    filters = %{
      since: DateTime.add(DateTime.utc_now(), -3600),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil
    }

    link = fn filters ->
      filters
      |> Analytics.findings()
      |> Enum.find(&(&1.id == "permission-Edit"))
      |> Map.get(:link)
    end

    assert link.(filters) == "/permissions?range=all"

    assert link.(Map.put(filters, :person, "ana@acme.dev")) ==
             "/sessions?range=all&person=ana%40acme.dev&approval=Edit"
  end

  test "the focus takes the best finding of each kind, not three allow rules" do
    # More allow rules than the focus has places, and fewer approvals in
    # each than the failures of one tool. No prompt has a wait time, so
    # both time kinds rank by count.
    for {tool, n} <- [{"Edit", 9}, {"Write", 8}, {"Glob", 7}, {"Grep", 6}], do: approvals(tool, n)
    tool_results("WebFetch", 40, 12)
    tool_results("Task", 20, 4)

    filters = %{
      since: DateTime.add(DateTime.utc_now(), -3600),
      until: DateTime.utc_now(),
      teams: :all,
      agent: nil
    }

    findings = Analytics.findings(filters)
    focus = Trim.focus(findings)

    assert Enum.map(focus, & &1.id) == ["tool-WebFetch", "permission-Edit"]
    assert Enum.uniq_by(focus, & &1.kind) == focus

    # The full list starts with the same findings, then the other allow
    # rules and failures.
    assert Enum.take(findings, 2) == focus
    assert "permission-Write" in Enum.map(findings, & &1.id)
    assert "tool-Task" in Enum.map(findings, & &1.id)
  end

  # A Claude Code session of team `team` with `requests` priced requests
  # that lists `skills` (`{name, description_bytes}`) and `servers`, and
  # runs the skills of `ran`.
  defp toolset_session(id, team, requests, skills, servers, ran) do
    at = DateTime.add(DateTime.utc_now(), -3600)
    common = [attr("session.id", id), attr("user.email", "#{id}@acme.dev")]

    records =
      for(
        i <- 1..requests//1,
        do: %{
          "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" =>
            common ++
              [
                attr("request_id", "#{id}-#{i}"),
                attr("model", "claude-sonnet-5-5"),
                attr("cache_read_tokens", "1000")
              ]
        }
      ) ++
        for name <- ran do
          %{
            "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
            "body" => %{"stringValue" => "claude_code.skill_activated"},
            "attributes" => common ++ [attr("skill.name", name)]
          }
        end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })

    Ingest.hook(
      %{
        "session_id" => id,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "skills" =>
            for(
              {name, bytes} <- skills,
              do: %{"name" => name, "scope" => "project", "description_bytes" => bytes}
            ),
          "mcp_servers" => for(name <- servers, do: %{"name" => name, "scope" => "user"})
        }
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => team,
        "x-geared-time" => "#{DateTime.to_unix(at)}"
      }
    )
  end

  test "the unused toolset finding counts the installed skills and MCP servers that did not run" do
    toolset_session("u1", "web", 20, [{"pr-review", 100_000}, {"deploy", 100_000}], ["linear"], [
      "pr-review"
    ])

    toolset_session("u2", "api", 1, [], ["sentry"], [])

    # u1 sent context sizes: the tools of linear take 40,000 bytes.
    context = fn id, server, bytes ->
      Ingest.hook(
        %{
          "session_id" => id,
          "hook_event_name" => "Stop",
          "geared_context" => %{
            "mcp_servers" => [
              %{
                "name" => server,
                "listed_tools" => 3,
                "loaded_tools" => 0,
                "listed_bytes" => bytes,
                "loaded_bytes" => 0,
                "deferred" => false
              }
            ],
            "skills" => []
          }
        },
        %{
          "x-geared-agent" => "claude_code",
          "x-geared-time" => "#{DateTime.to_unix(DateTime.utc_now()) - 60}"
        }
      )
    end

    context.("u1", "linear", 40_000)

    filters = fn teams ->
      %{
        since: DateTime.add(DateTime.utc_now(), -2 * 3600),
        until: DateTime.utc_now(),
        teams: teams,
        agent: nil
      }
    end

    # deploy: Claude Code cuts the description to 1,536 bytes, 384 tokens
    # in each of 20 requests, at $0.10 per million cache read tokens.
    # linear: 40,000 bytes, 10,000 tokens in each of 20 requests: $0.02.
    assert %{title: title, detail: detail, usd: usd, link: link} =
             Trim.unused_toolset(filters.(["web"]))

    assert title == "Installed, but not used: 1 installed skill and 1 MCP server"

    assert detail ==
             "1 installed skill and 1 MCP server ran 0 times. The skills cost <$0.01 in context. The MCP servers cost $0.02 in context."

    assert_in_delta usd, (384 + 10_000) * 20 * 1.0e-7, 1.0e-12
    assert link == "/toolset?range=all&kind=skill"

    # Below $1, Home and the digest leave the finding out.
    refute "unused-toolset" in Enum.map(Analytics.findings(filters.(["web"])), & &1.id)

    assert %{usd: +0.0, link: "/toolset?range=all&kind=mcp", detail: mcp_only} =
             Trim.unused_toolset(filters.(["api"]))

    assert mcp_only ==
             "1 installed MCP server ran 0 times. The client sent no context size, so the cost of the MCP servers is not known."

    # At $1 or more, the MCP cost alone puts the finding on Home and in the
    # digest: 1,000,000,000 bytes in 1 request.
    context.("u2", "sentry", 1_000_000_000)
    assert %{usd: usd} = Trim.unused_toolset(filters.(["api"]))
    assert_in_delta usd, 25.0, 1.0e-9
    assert "unused-toolset" in Enum.map(Analytics.findings(filters.(["api"])), & &1.id)

    assert Trim.unused_toolset(filters.(["ops"])) == nil
  end
end
