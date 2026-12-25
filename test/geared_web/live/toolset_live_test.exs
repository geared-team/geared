defmodule GearedWeb.ToolsetLiveTest do
  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}

  defp ingest(team, records) do
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  # Tool results of one session: `{tool, success, error_type}` for each
  # call. An MCP tool comes as Claude Code sends it with
  # OTEL_LOG_TOOL_DETAILS=1.
  defp tool_session(id, email, calls) do
    at = DateTime.add(DateTime.utc_now(), -3600)

    records =
      for {{tool, success, error_type}, i} <- Enum.with_index(calls) do
        name =
          case Geared.Analytics.Mcp.parse(tool) do
            {server, name} ->
              [
                attr("tool_name", "mcp_tool"),
                attr(
                  "tool_parameters",
                  JSON.encode!(%{"mcp_server_name" => server, "mcp_tool_name" => name})
                )
              ]

            _ ->
              [attr("tool_name", tool)]
          end

        error = if error_type, do: [attr("error_type", error_type)], else: []

        %{
          "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" =>
            [
              attr("session.id", id),
              attr("user.email", email),
              attr("tool_use_id", "#{id}-#{i}"),
              attr("success", success)
            ] ++ name ++ error
        }
      end

    ingest("web", records)
  end

  # A Claude Code session of `email` in team design that lists `installed`
  # and runs `ran`.
  defp skill_session(id, email, installed, ran) do
    at = DateTime.add(DateTime.utc_now(), -3600)
    common = [attr("session.id", id), attr("user.email", email)]

    ingest(
      "design",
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
    )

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

  defp session_ids(view) do
    view
    |> render()
    |> LazyHTML.from_fragment()
    |> LazyHTML.query("#sessions-table tbody tr")
    |> LazyHTML.attribute("id")
    |> Enum.sort()
  end

  test "/mcp and /skills keep their query and select their kind", %{conn: conn} do
    assert redirected_to(get(conn, "/mcp?range=7d&team=web&kind=skill")) ==
             "/toolset?kind=mcp&range=7d&team=web"

    assert redirected_to(get(conn, "/skills?from=2026-11-01&to=2026-11-07")) ==
             "/toolset?kind=skill&from=2026-11-01&to=2026-11-07"

    assert redirected_to(get(conn, "/skills")) == "/toolset?kind=skill"

    {:ok, view, _html} = live(conn, "/toolset?kind=mcp&range=7d")
    assert has_element?(view, "#kind-mcp[aria-current=page]")
    assert has_element?(view, "#toolset", "MCP servers")
  end

  test "the answer names the tool with the most failures, and its count opens the same failures",
       %{conn: conn} do
    tool_session("b1", "ana@acme.com", [
      {"Bash", false, "ShellError"},
      {"Bash", false, nil},
      {"Bash", true, nil},
      {"Read", false, "FileError"}
    ])

    tool_session("b2", "bo@acme.com", [{"Bash", false, "ShellError"}, {"Read", true, nil}])

    {:ok, view, _html} = live(conn, ~p"/toolset")

    assert has_element?(
             view,
             "#answer-text",
             "Bash had the most failures: 3 of 4 calls (75.0%). All tools: 4 of 6 calls failed"
           )

    assert has_element?(view, "#toolset-table-Bash-failures", "3")

    {:ok, failures, _html} =
      view
      |> element("#toolset-table-Bash-failures")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(failures, "#chip-tool-Bash")
    assert has_element?(failures, "#tool-failures", "3 failures")

    {:ok, view, _html} = live(conn, ~p"/toolset")

    {:ok, failures, _html} =
      view
      |> element("#failure-bars-Bash a")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(failures, "#tool-failures", "3 failures")
  end

  test "the answer compares the failures of all tools with the period before" do
    now = [%{tool: "Bash", calls: 40, failures: 4}, %{tool: "Read", calls: 60, failures: 1}]

    assert GearedWeb.ToolsetLive.answer(now, [%{tool: "Bash", calls: 50, failures: 1}]) ==
             "Bash had the most failures: 4 of 40 calls (10.0%). All tools: 5 of 100 calls failed (5.0%), against 2.0% in the period before."

    assert GearedWeb.ToolsetLive.answer(now, nil) =~ ~r/failed \(5\.0%\)\.$/
    assert GearedWeb.ToolsetLive.answer(now, []) =~ ~r/failed \(5\.0%\)\.$/
  end

  test "the skills answer names the skill with the most runs and the skills nobody ran" do
    skill = fn name, installed, used, runs ->
      %{name: name, installed: installed, used: used, runs: runs}
    end

    assert GearedWeb.ToolsetLive.skill_answer([
             skill.("review", 3, 2, 5),
             skill.("triage", 0, 1, 9),
             skill.("deploy", 2, 0, 0)
           ]) == "triage ran the most: 9 runs by 1 person. 1 installed skill did not run."

    assert GearedWeb.ToolsetLive.skill_answer([skill.("deploy", 2, 0, 0)]) ==
             "No skill ran in this period. 1 installed skill did not run."

    server = fn name, calls, failures, installed, people ->
      %{
        server: name,
        calls: calls,
        failures: failures,
        installed: installed,
        people: people,
        connect_failures: 0,
        connect_people: 0
      }
    end

    servers = [
      server.("github", 10, 1, 2, 2),
      server.("linear", 4, 2, 0, 1),
      server.("sentry", 0, 0, 3, 0)
    ]

    assert GearedWeb.ToolsetLive.mcp_answer(servers) ==
             "The MCP server linear had the most failures: 2 of 4 calls (50.0%). All MCP servers: 3 of 14 calls failed (21.4%). 1 installed MCP server was not used."

    broken = %{server.("notes", 0, 0, 0, 0) | connect_failures: 3, connect_people: 2}

    assert GearedWeb.ToolsetLive.mcp_answer([broken | servers]) ==
             "The MCP server linear had the most failures: 2 of 4 calls (50.0%). All MCP servers: 3 of 14 calls failed (21.4%). The MCP server notes failed to connect 3 times for 2 people. 1 installed MCP server was not used."
  end

  test "each tab shows only the findings of its kind", %{conn: conn} do
    calls = for i <- 1..20, do: {"Bash", i > 5, if(i <= 5, do: "ShellError")}
    tool_session("f1", "ana@acme.com", calls ++ [{"mcp__github__get_issue", true, nil}])

    Geared.Ingest.hook(
      %{
        "session_id" => "f1",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "mcp_servers" => [
            %{"name" => "github", "scope" => "user"},
            %{"name" => "linear", "scope" => "project"}
          ]
        }
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600))}"
      }
    )

    {:ok, tools, _html} = live(conn, ~p"/toolset")
    assert has_element?(tools, "#finding-tool-Bash")
    refute has_element?(tools, "#finding-unused-toolset")

    {:ok, mcp, _html} = live(conn, ~p"/toolset?kind=mcp")
    refute has_element?(mcp, "#finding-tool-Bash")
    assert has_element?(mcp, "#finding-unused-toolset", "1 installed MCP server ran 0 times.")

    {:ok, subagents, _html} = live(conn, ~p"/toolset?kind=subagent")
    refute has_element?(subagents, "#finding-tool-Bash")
    refute has_element?(subagents, "#finding-unused-toolset")

    # Home still shows the finding of all kinds.
    {:ok, home, _html} = live(conn, ~p"/?findings=all")
    assert has_element?(home, "#finding-tool-Bash")
  end

  test "an installed MCP server without a use shows Not used", %{conn: conn} do
    tool_session("n1", "ana@acme.com", [{"mcp__github__get_issue", true, nil}])

    Geared.Ingest.hook(
      %{
        "session_id" => "n1",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "mcp_servers" => [
            %{"name" => "github", "scope" => "user"},
            %{"name" => "linear", "scope" => "project"}
          ]
        }
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => "web",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600))}"
      }
    )

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=mcp")

    assert has_element?(view, "#toolset-table-linear-unused", "Not used")
    refute has_element?(view, "#toolset-table-github-unused")
    assert has_element?(view, "#answer-text", "1 installed MCP server was not used.")
    assert has_element?(view, "#finding-unused-toolset", "1 installed MCP server ran 0 times.")
    assert has_element?(view, "#mcp-context-gap")

    # n1 sends context sizes: the tools of linear take 40,000 bytes in one
    # priced request, 10,000 tokens at $0.10 per million cache reads.
    at = DateTime.add(DateTime.utc_now(), -1800)

    ingest("web", [
      %{
        "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
        "body" => %{"stringValue" => "claude_code.api_request"},
        "attributes" => [
          attr("session.id", "n1"),
          attr("user.email", "ana@acme.com"),
          attr("request_id", "r-n1"),
          attr("model", "claude-sonnet-5-5")
        ]
      }
    ])

    Geared.Ingest.hook(
      %{
        "session_id" => "n1",
        "hook_event_name" => "Stop",
        "geared_context" => %{
          "mcp_servers" => [
            %{
              "name" => "linear",
              "listed_tools" => 4,
              "loaded_tools" => 0,
              "listed_bytes" => 40_000,
              "loaded_bytes" => 0,
              "deferred" => false
            }
          ],
          "skills" => []
        }
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=mcp")
    refute has_element?(view, "#mcp-context-gap")

    assert has_element?(
             view,
             "#finding-unused-toolset",
             "The MCP servers cost <$0.01 in context."
           )

    assert view |> element("#toolset-table-linear") |> render() =~ "&lt;$0.01"
  end

  test "the subagents kind shows the spend of each subagent type and opens its sessions", %{
    conn: conn
  } do
    at = DateTime.add(DateTime.utc_now(), -3600)
    common = [attr("session.id", "sa1"), attr("user.email", "ana@acme.com")]

    ingest(
      "web",
      for {source, i} <- Enum.with_index([nil, "agent:builtin:Explore"]) do
        %{
          "timeUnixNano" => "#{DateTime.to_unix(DateTime.add(at, i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.api_request"},
          "attributes" =>
            common ++
              [attr("request_id", "sa1-#{i}"), attr("cost_usd", "1")] ++
              if(source, do: [attr("query_source", source)], else: [])
        }
      end
    )

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=subagent")

    assert has_element?(view, "#kind-subagent[aria-current=page]")

    assert has_element?(
             view,
             "#answer-text",
             "Explore had the most spend: $1.00 in 1 session, 50% of the spend of these sessions."
           )

    assert has_element?(view, "#toolset-table-Explore")
    assert has_element?(view, "#subagents-how", "custom")

    view |> element("#cost-bars-Explore a") |> render_click()
    {path, _flash} = assert_redirect(view)
    assert path =~ "subagent=Explore"
  end

  test "the kind switch changes the charts and the table in place", %{conn: conn} do
    tool_session("k1", "ana@acme.com", [{"Bash", false, nil}])
    skill_session("k2", "wren@acme.com", ["review"], ["review"])

    {:ok, view, _html} = live(conn, ~p"/toolset?sort=failures")
    assert has_element?(view, "#failure-bars-Bash")

    view |> element("#kind-skill") |> render_click()
    assert_patch(view, "/toolset?kind=skill")
    assert has_element?(view, "#kind-skill[aria-current=page]")
    assert has_element?(view, "#installed-review")
    assert has_element?(view, "#toolset-table-review")
    refute has_element?(view, "#failure-bars")

    view |> element("#kind-tool") |> render_click()
    assert_patch(view, "/toolset?kind=tool")
    assert has_element?(view, "#toolset-table-Bash")
    refute has_element?(view, "#skills-impact")
  end

  test "the MCP servers without MCP calls name the missing tool details", %{conn: conn} do
    tool_session("e1", "ana@acme.com", [{"Bash", true, nil}])

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=mcp&range=all")
    assert has_element?(view, "#toolset", "No MCP call with a server name")
    assert has_element?(view, "#mcp-gap")
  end

  test "a Codex server used only from exec calls has calls, so the answer counts them and no gap shows",
       %{conn: conn} do
    Geared.Ingest.hook(
      %{
        "session_id" => "x1",
        "user_email" => "ana@acme.com",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__docs__search" => 2}
      },
      %{
        "x-geared-agent" => "codex",
        "x-geared-team" => "web",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600))}"
      }
    )

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=mcp")
    assert has_element?(view, "#answer-text", "No MCP call failed in this period: 0 of 1 call.")
    refute has_element?(view, "#mcp-gap")
  end

  test "the MCP servers and tools link each count to its rows", %{conn: conn} do
    tool_session("m1", "ana@acme.com", [
      {"mcp__github__get_issue", true, nil},
      {"mcp__github__get_issue", false, "McpError"},
      {"mcp__github__create_pr", true, nil},
      {"mcp_tool", true, nil}
    ])

    tool_session("m2", "bo@acme.com", [{"mcp__grafana__query", true, nil}])

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=mcp")

    assert has_element?(view, "#mcp-unnamed", "1 MCP call in 1 session has no server name")

    assert has_element?(
             view,
             "#toolset-table-github-low-confidence",
             "Low confidence: 3 calls"
           )

    {:ok, failures, _html} =
      view
      |> element("#toolset-table-github-failures")
      |> render_click()
      |> follow_redirect(conn)

    assert has_element?(failures, "#chip-mcp_server-github")
    assert has_element?(failures, "#kind-Mcp", "Mcp")

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=tool")

    {:ok, sessions, _html} =
      view
      |> element("#toolset-table-mcp__grafana__query-calls")
      |> render_click()
      |> follow_redirect(conn)

    assert session_ids(sessions) == ["session-m2"]

    conn = get(conn, ~p"/export/toolset?kind=tool")
    [header | rows] = conn |> response(200) |> String.split("\r\n", trim: true)
    assert header =~ "Tool,MCP server,Tool calls,Failures"
    assert length(rows) == 3
  end

  test "the skill loads show the loads, sessions and tokens per load of the context data",
       %{conn: conn} do
    for {id, i} <- [{"l1", 0}, {"l1", 1}, {"l2", 2}] do
      ingest("design", [
        %{
          "timeUnixNano" =>
            "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600 + i), :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", "ana@acme.com"),
            attr("tool_use_id", "#{id}-#{i}"),
            attr("tool_name", "Skill"),
            attr("success", "true"),
            attr("tool_parameters", JSON.encode!(%{"skill_name" => "review"})),
            attr("tool_result_size_bytes", "8000")
          ]
        }
      ])
    end

    tokens = div(8000, Geared.Analytics.Context.bytes_per_token())

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=skill")
    assert has_element?(view, "#skill-loads-review td", "3")
    assert has_element?(view, "#skill-loads-review td", "2")
    assert has_element?(view, "#skill-loads-review td", GearedWeb.Format.compact(tokens))

    {:ok, context, _html} = live(conn, ~p"/context")
    refute has_element?(context, "#skills")
  end

  test "a server that fails to connect shows its failures on the MCP tab", %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(), -3600)

    for {id, email} <- [{"c1", "ana@acme.com"}, {"c2", "ana@acme.com"}, {"c3", "bo@acme.com"}] do
      ingest("web", [
        %{
          "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.mcp_server_connection"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", email),
            attr("status", "failed"),
            attr("server_name", "notes"),
            attr("transport_type", "stdio")
          ]
        }
      ])
    end

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=mcp")

    assert has_element?(view, "#toolset-table-notes-connect-failures", "3")
    assert has_element?(view, "#toolset-table-notes-connect-people", "2 people")

    assert has_element?(
             view,
             "#answer-text",
             "The MCP server notes failed to connect 3 times for 2 people."
           )
  end

  test "the plugins tab shows Not used only for a plugin whose use Geared can see",
       %{conn: conn} do
    Geared.Ingest.hook(
      %{
        "session_id" => "p1",
        "user_email" => "ana@acme.com",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "plugins" => ["docs@market", "hooky@market"],
          "skills" => [%{"name" => "docs:write", "scope" => "plugin"}]
        }
      },
      %{
        "x-geared-agent" => "claude_code",
        "x-geared-team" => "web",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600))}"
      }
    )

    {:ok, view, _html} = live(conn, ~p"/toolset?kind=plugin")

    assert has_element?(view, "#toolset-table-docs-market-unused", "Not used")
    refute has_element?(view, "#toolset-table-hooky-market-unused")
    assert has_element?(view, "#toolset-table-hooky-market-unseen", "Not seen")
    assert has_element?(view, "#answer-text", "1 installed plugin was not used.")
    assert has_element?(view, "#plugins-reporting", "1 person sent a list of plugins")
  end

  describe "skills" do
    setup do
      skill_session("w1", "wren@acme.com", ["review", "deploy"], ["review"])
      skill_session("w2", "walt@acme.com", ["review"], ["triage"])
      :ok
    end

    test "the answer follows the tab", %{conn: conn} do
      tool_session("t1", "wren@acme.com", [{"WebFetch", false, nil}, {"Read", true, nil}])

      {:ok, view, _} = live(conn, ~p"/toolset")
      assert has_element?(view, "#answer-text", "WebFetch had the most failures")

      {:ok, view, _} = live(conn, ~p"/toolset?kind=skill")
      refute has_element?(view, "#answer-text", "WebFetch")
      assert has_element?(view, "#answer-text", "1 installed skill did not run.")

      {:ok, view, _} = live(conn, ~p"/toolset?kind=mcp")
      assert has_element?(view, "#answer-text", "No MCP call with a server name in this period.")
    end

    test "the skill list coverage names each agent, with Claude Code first", %{conn: conn} do
      Geared.Ingest.hook(
        %{
          "session_id" => "x1",
          "hook_event_name" => "UserPromptSubmit",
          "prompt_id" => "p1",
          "user_email" => "wren@acme.com"
        },
        %{
          "x-geared-agent" => "codex",
          "x-geared-time" => "#{System.system_time(:millisecond) - 60_000}"
        }
      )

      {:ok, view, _} = live(conn, ~p"/toolset?kind=skill")
      render_async(view)

      assert has_element?(
               view,
               "#skills-coverage",
               "Claude Code 2 of 2, Codex 0 of 1."
             )

      assert has_element?(view, "#skills-health")
    end

    test "show installed and run and cost to a lead, without the comparison" do
      lead = user_fixture(role: "lead", teams: ["design"])
      {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/toolset?kind=skill")

      assert has_element?(view, "#installed-deploy", "Not used")
      assert has_element?(view, "#installed-triage", "Not in a list")
      assert has_element?(view, "#toolset-table-deploy-unused", "Not used")
      assert has_element?(view, "#toolset-table-review-cost", "Not collected")
      assert has_element?(view, "#toolset-table-review-sessions", "1")
      refute has_element?(view, "#skills-impact")
    end
  end

  test "the tools tab shows the edit decisions of the telemetry", %{conn: conn} do
    {:ok, empty, _html} = live(conn, ~p"/toolset?range=all")
    assert has_element?(empty, "#edit-decisions", "Claude Code reported no edit decisions")

    metrics = Geared.Fixtures.otlp("claude_metrics")

    points = [
      "resourceMetrics",
      Access.all(),
      "scopeMetrics",
      Access.all(),
      "metrics",
      Access.all(),
      "sum",
      "dataPoints",
      Access.all()
    ]

    now = System.os_time(:nanosecond)
    Geared.Ingest.ingest("metrics", put_in(metrics, points ++ ["timeUnixNano"], to_string(now)))

    {:ok, view, _html} = live(conn, ~p"/toolset?range=all")
    # One accepted edit and no rejected edit.
    assert has_element?(
             view,
             "#edit-decisions",
             "1 accepted and 0 rejected by a person (100.0% accepted)"
           )

    {:ok, mcp, _html} = live(conn, ~p"/toolset?kind=mcp&range=all")
    refute has_element?(mcp, "#edit-decisions")
  end
end
