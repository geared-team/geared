defmodule Geared.Analytics.McpTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.Analytics.Mcp
  alias Geared.Ingest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => to_string(v)}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session with a priced request and one tool result for
  # each call: `{server, tool, success, bytes}`, or `:unnamed` for a call
  # without OTEL_LOG_TOOL_DETAILS=1.
  defp session(id, team, email, at, calls) do
    common = [attr("session.id", id), attr("user.email", email)]

    results =
      for {call, i} <- Enum.with_index(calls) do
        extra =
          case call do
            :unnamed ->
              [attr("tool_name", "mcp_tool"), attr("success", "true")]

            {server, tool, success, bytes} ->
              [
                attr("tool_name", "mcp_tool"),
                attr("success", success),
                attr("tool_result_size_bytes", bytes),
                attr(
                  "tool_parameters",
                  JSON.encode!(%{"mcp_server_name" => server, "mcp_tool_name" => tool})
                )
              ]
          end

        %{
          "timeUnixNano" => nanos(DateTime.add(at, 10 + i)),
          "body" => %{"stringValue" => "claude_code.tool_result"},
          "attributes" => common ++ [attr("tool_use_id", "#{id}-#{i}") | extra]
        }
      end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++
                      [
                        attr("request_id", "r-#{id}"),
                        attr("model", "claude-sonnet-4-5"),
                        attr("cost_usd", 1.0)
                      ]
                }
                | results
              ]
            }
          ]
        }
      ]
    })
  end

  defp filters(teams \\ :all) do
    until = DateTime.utc_now()
    %{since: DateTime.add(until, -30 * 86_400), until: until, teams: teams}
  end

  test "parse reads the server and the tool of an MCP name" do
    assert Mcp.parse("mcp__github__get_issue") == {"github", "get_issue"}
    assert Mcp.parse("mcp__linear__issues__list") == {"linear", "issues__list"}
    assert Mcp.parse("mcp_tool") == :unnamed

    for name <- ["mcp__github", "mcp____x", "mcp__github__", "Bash", "mcp", nil] do
      assert Mcp.parse(name) == nil
    end
  end

  test "the report counts each server and tool, and the unnamed calls" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    session("m1", "web", "ana@acme.com", at, [
      {"github", "get_issue", true, 4_000},
      {"github", "get_issue", false, 0},
      {"github", "create_pr", true, 400},
      :unnamed
    ])

    session("m2", "api", "bo@acme.com", at, [{"github", "get_issue", true, 4_000}])
    session("m3", "api", "bo@acme.com", at, [{"grafana", "query", true, 40_000}])

    page = Mcp.page(filters())

    assert [github, grafana] = page.servers
    assert %{server: "github", calls: 4, failures: 1, sessions: 2, people: 2, tools: 2} = github
    assert %{server: "grafana", calls: 1, sessions: 1, people: 1, tools: 1} = grafana

    assert [get_issue, create_pr, query] = page.tools
    assert %{name: "mcp__github__get_issue", calls: 3, failures: 1, sessions: 2} = get_issue
    assert %{tool: "create_pr", calls: 1} = create_pr
    assert %{server: "grafana", tool: "query"} = query

    # The tools of a server add up to the server.
    for key <- [:calls, :failures] do
      assert Enum.sum_by(Enum.filter(page.tools, &(&1.server == "github")), &Map.get(&1, key)) ==
               Map.get(github, key)
    end

    assert %{calls: 1, sessions: 1} = page.unnamed

    # 8,000 bytes of results are 2,000 tokens at 4 bytes for each token.
    assert get_issue.tokens == div(8_000, Geared.Analytics.Context.bytes_per_token())
    assert get_issue.cost > 0
    assert Enum.sum(get_issue.trend) == 3
    assert Enum.count(get_issue.trend) == 30

    assert Mcp.page(filters(["api"])).servers |> Enum.map(&{&1.server, &1.calls}) ==
             [{"github", 1}, {"grafana", 1}]

    assert Enum.sort(Mcp.session_ids(filters(), "github")) == ["m1", "m2"]
    assert Geared.Analytics.tool_sessions(filters(), "mcp__github__create_pr") == ["m1"]
  end

  # A Claude Code session start of `email` that lists the MCP servers
  # `servers`, and a hook size for each tool name of `sized`.
  defp hooks(id, team, email, at, servers, sized) do
    headers = %{
      "x-geared-agent" => "claude_code",
      "x-geared-team" => team,
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    }

    Ingest.hook(
      %{
        "session_id" => id,
        "user_email" => email,
        "hook_event_name" => "SessionStart",
        "geared_config" => %{
          "mcp_servers" => Enum.map(servers, &%{"name" => &1, "scope" => "user"})
        }
      },
      headers
    )

    for {tool, i} <- Enum.with_index(sized) do
      Ingest.hook(
        %{
          "session_id" => id,
          "user_email" => email,
          "hook_event_name" => "PostToolUse",
          "tool_use_id" => "#{id}-h#{i}",
          "tool_name" => tool,
          "tool_result_bytes" => 500
        },
        headers
      )
    end
  end

  test "a server is used with a call or a hook size, and installed from the lists" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # Ana calls github with the tool details. Her Granola call has no
    # details, so only the hook names the server, and the hook call counts.
    session("i1", "web", "ana@acme.com", at, [{"github", "get_issue", true, 400}, :unnamed])

    hooks("i1", "web", "ana@acme.com", at, ["github", "claude.ai Granola", "linear"], [
      "mcp__claude_ai_Granola__list_meetings"
    ])

    # Bo lists linear and uses nothing. Cy uses sentry with no list.
    hooks("i2", "web", "bo@acme.com", at, ["linear"], [])
    session("i3", "web", "cy@acme.com", at, [{"sentry", "issues", true, 400}])

    page = Mcp.page(filters())
    servers = Map.new(page.servers, &{&1.server, &1})

    assert %{installed: 1, people: 1, calls: 1, sessions: 1} = servers["github"]
    assert %{installed: 1, people: 1, calls: 1, sessions: 1} = servers["claude_ai_Granola"]
    assert %{installed: 2, people: 0, calls: 0, sessions: 0, last_used: nil} = servers["linear"]
    assert %{installed: 0, people: 1} = servers["sentry"]
    assert %DateTime{} = servers["claude_ai_Granola"].last_used
    assert page.reporting == 2

    assert Mcp.session_ids(filters(), "claude_ai_Granola") == ["i1"]

    assert Geared.Analytics.tool_sessions(filters(), "mcp__claude_ai_Granola__list_meetings") ==
             ["i1"]

    assert Mcp.page(filters(["api"])).servers == []
  end

  test "a server name with __ after the character rule matches its tools in every reader" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # "Linear (prod)" becomes Linear__prod_, so the tool names hold a __
    # inside the server name. "Linear" is also listed, and is not used.
    hooks("p1", "web", "ana@acme.com", at, ["Linear (prod)", "Linear"], [
      "mcp__Linear__prod___list_issues"
    ])

    page = Mcp.page(filters())
    servers = Map.new(page.servers, &{&1.server, &1})

    assert %{installed: 1, people: 1} = servers["Linear__prod_"]
    assert %{installed: 1, people: 0} = servers["Linear"]
    assert [%{server: "Linear__prod_", tool: "list_issues"}] = page.tools
    assert Mcp.session_ids(filters(), "Linear__prod_") == ["p1"]
    assert Mcp.session_ids(filters(), "Linear") == []
    assert Mcp.unused(filters()) == ["Linear"]
    assert Mcp.by_root(filters())["p1"] == MapSet.new(["Linear__prod_"])
  end

  test "only people with a list count as installed, so another agent or no person has no unused server" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)
    hooks("g1", "web", "ana@acme.com", at, ["github"], [])

    # A session start without a person lists sentry.
    Ingest.hook(
      %{
        "session_id" => "g2",
        "hook_event_name" => "SessionStart",
        "geared_config" => %{"mcp_servers" => [%{"name" => "sentry", "scope" => "user"}]}
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    assert Mcp.unused(filters()) == ["github"]
    assert Mcp.unused(Map.put(filters(), :agent, "cursor")) == []
    assert Mcp.page(Map.put(filters(), :agent, "cursor")).servers == []

    servers = Map.new(Mcp.page(filters()).servers, &{&1.server, &1})
    assert %{installed: 0} = servers["sentry"]
  end

  # The body that geared-cli queues for a Codex exec call whose code calls
  # tools.mcp__docs__search two times (`geared::keep`).
  @exec ~S({"session_id":"c-s1","hook_event_name":"PostToolUse","tool_use_id":"call_1","tool_name":"exec","tool_input_bytes":150,"tool_result_bytes":6,"mcp_tools":{"mcp__docs__search":2}})

  test "the MCP tools of a Codex exec call count as uses of their server, and the exec call keeps the sizes" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    Ingest.hook(Map.put(JSON.decode!(@exec), "user_email", "ana@acme.com"), %{
      "x-geared-agent" => "codex",
      "x-geared-time" => "#{DateTime.to_unix(at)}"
    })

    page = Mcp.page(filters())
    # Codex sends no MCP tool name in OpenTelemetry, so the exec call is
    # the call.
    assert [%{server: "docs", people: 1, sessions: 1, calls: 1, trend: trend}] = page.servers
    assert Enum.sum(trend) == 1

    assert [%{name: "mcp__docs__search", tool: "search", people: 1}] =
             Enum.filter(page.tools, &(&1.server == "docs"))

    assert Mcp.session_ids(filters(), "docs") == ["c-s1"]
    assert Mcp.by_root(filters())["c-s1"] == MapSet.new(["docs"])

    # The sizes stay on the exec row, so the bytes count once. The context
    # page counts only calls with a size, so the MCP tool has no row there.
    sizes = Map.new(Geared.Analytics.Context.context_by_tool(filters()), &{&1.tool, &1})
    assert %{calls: 1, bytes: 6} = sizes["exec"]
    refute Map.has_key?(sizes, "mcp__docs__search")
  end

  test "a - in a server name matches the _ of the Codex tool names, so the agents share one server" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # Claude Code keeps the - of my-notes in its tool names. Codex
    # changes it to _.
    hooks("d1", "web", "ana@acme.com", at, ["my-notes"], ["mcp__my-notes__list"])

    Ingest.hook(
      %{
        "session_id" => "d2",
        "user_email" => "bruno@acme.com",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__my_notes__search" => 1}
      },
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    page = Mcp.page(filters())
    assert [%{server: "my_notes", installed: 1, people: 2, tools: 2}] = page.servers

    assert page.tools
           |> Enum.filter(&(&1.server == "my_notes"))
           |> Enum.map(& &1.tool)
           |> Enum.sort() ==
             ["list", "search"]

    assert Enum.sort(Mcp.session_ids(filters(), "my_notes")) == ["d1", "d2"]
    assert Mcp.unused(filters()) == []
  end

  test "tool names that differ only in - and _ are one tool in the rows, the drills and the last use" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # Claude Code names the tool mcp__chrome-devtools__click in its hooks
    # and in OpenTelemetry. A Codex exec call names it
    # mcp__chrome_devtools__click.
    hooks("t1", "web", "ana@acme.com", at, ["chrome-devtools"], ["mcp__chrome-devtools__click"])
    session("t3", "web", "cy@acme.com", at, [{"chrome-devtools", "click", false, 100}])

    Ingest.hook(
      %{
        "session_id" => "t2",
        "user_email" => "bo@acme.com",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__chrome_devtools__click" => 1}
      },
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    page = Mcp.page(filters())

    assert [%{server: "chrome_devtools", tools: 1, people: 3, calls: 3, failures: 1}] =
             page.servers

    assert [
             %{
               name: "mcp__chrome_devtools__click",
               tool: "click",
               people: 3,
               last_used: %DateTime{}
             }
           ] =
             Enum.filter(page.tools, &(&1.server == "chrome_devtools"))

    for name <- ["mcp__chrome_devtools__click", "mcp__chrome-devtools__click"] do
      assert Enum.sort(Geared.Analytics.tool_sessions(filters(), name)) == ["t1", "t2", "t3"]
      assert Geared.Analytics.tool_error_sessions(filters(), name) == ["t3"]
      assert %{total: 1} = Geared.Analytics.ToolFailures.kinds(filters(), tool: name)
    end

    # A link with - in the server name finds the server too.
    for server <- ["chrome_devtools", "chrome-devtools"] do
      assert Enum.sort(Mcp.session_ids(filters(), server)) == ["t1", "t2", "t3"]
      assert %{total: 1} = Geared.Analytics.ToolFailures.kinds(filters(), mcp_server: server)
    end
  end

  test "a drill takes the server part from the lists and compares the tool part as it is" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # The server "a (b-c)" is a__b-c_ in Claude Code and a__b_c_ in Codex.
    # The tool parts get-issue and get_issue are two tools.
    hooks("d1", "web", "ana@acme.com", at, ["a (b-c)"], ["mcp__a__b-c___search"])
    hooks("d3", "web", "cy@acme.com", at, [], ["mcp__a__b-c___get-issue"])

    exec = fn id, email, tool ->
      Ingest.hook(
        %{
          "session_id" => id,
          "user_email" => email,
          "hook_event_name" => "PostToolUse",
          "tool_use_id" => "call_1",
          "tool_name" => "exec",
          "tool_result_bytes" => 6,
          "mcp_tools" => %{tool => 1}
        },
        %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}
      )
    end

    exec.("d2", "bo@acme.com", "mcp__a__b_c___search")
    exec.("d4", "di@acme.com", "mcp__a__b_c___get_issue")

    assert [%{server: "a__b_c_", tools: 3, people: 4}] = Mcp.page(filters()).servers

    for name <- ["mcp__a__b_c___search", "mcp__a__b-c___search"] do
      assert Enum.sort(Geared.Analytics.tool_sessions(filters(), name)) == ["d1", "d2"]
    end

    assert Geared.Analytics.tool_sessions(filters(), "mcp__a__b-c___get-issue") == ["d3"]
    assert Geared.Analytics.tool_sessions(filters(), "mcp__a__b_c___get_issue") == ["d4"]
    assert Enum.sort(Mcp.session_ids(filters(), "a__b-c_")) == ["d1", "d2", "d3", "d4"]
  end

  test "a tool name without a tool part after the server is not an MCP tool" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # The code of an exec call can name tools.mcp__docs, and a hook can
    # send mcp__notes__. Neither has a tool.
    hooks("e1", "web", "ana@acme.com", at, ["notes"], ["mcp__notes__"])

    Ingest.hook(
      %{
        "session_id" => "e2",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__docs" => 1}
      },
      %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}
    )

    page = Mcp.page(filters())
    assert [%{server: "notes", people: 0}] = page.servers
    assert %{server: nil} = Enum.find(page.tools, &(&1.name == "mcp__docs"))
    assert %{server: nil} = Enum.find(page.tools, &(&1.name == "mcp__notes__"))
  end

  # The body that geared-cli queues for the session end of its
  # tests/fixtures/codex_rollout.jsonl (`geared::queue_event`).
  @codex_end ~S({"session_id":"s1","hook_event_name":"SessionEnd","geared_context":{"mcp_servers":[{"name":"docs","listed_tools":0,"loaded_tools":1,"listed_bytes":46,"loaded_bytes":147,"deferred":true},{"name":"acme__wiki","listed_tools":0,"loaded_tools":1,"listed_bytes":32,"loaded_bytes":78,"deferred":true},{"name":"plain","listed_tools":0,"loaded_tools":0,"listed_bytes":15,"loaded_bytes":0,"deferred":true}],"skills":[{"name":"team:review","listed_bytes":85},{"name":"alpha","listed_bytes":81}]}})

  test "the servers in the context sizes of a session count as installed" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)
    codex = %{"x-geared-agent" => "codex", "x-geared-time" => "#{DateTime.to_unix(at)}"}

    end_body =
      @codex_end
      |> JSON.decode!()
      |> Map.merge(%{"session_id" => "x1", "user_email" => "ana@acme.com"})

    Ingest.hook(end_body, codex)

    # The code of an exec call uses a tool of acme__wiki, whose name holds
    # __: the list decides the server.
    Ingest.hook(
      %{
        "session_id" => "x1",
        "user_email" => "ana@acme.com",
        "hook_event_name" => "PostToolUse",
        "tool_use_id" => "call_1",
        "tool_name" => "exec",
        "tool_result_bytes" => 6,
        "mcp_tools" => %{"mcp__acme__wiki__search" => 1}
      },
      codex
    )

    page = Mcp.page(filters())
    servers = Map.new(page.servers, &{&1.server, &1})
    assert %{installed: 1, people: 1} = servers["acme__wiki"]
    assert %{installed: 1, people: 0} = servers["docs"]
    assert page.reporting == 1
    assert Mcp.unused(filters()) == ["docs", "plain"]
    assert Mcp.unused(Map.put(filters(), :agent, "codex")) == ["docs", "plain"]
    assert Mcp.unused(Map.put(filters(), :agent, "claude_code")) == []
    assert Mcp.configured(["x1"]) == %{"x1" => MapSet.new(["docs", "acme__wiki", "plain"])}

    # The context sizes of a Claude Code session are a list too.
    Ingest.hook(
      Map.put(end_body, "session_id", "x2"),
      Map.put(codex, "x-geared-agent", "claude_code")
    )

    assert Mcp.configured(["x2"]) == %{"x2" => MapSet.new(["docs", "acme__wiki", "plain"])}
  end

  test "a server that only the context sizes name counts as installed, and its cost enters the unused finding" do
    at = DateTime.add(DateTime.utc_now(), -2 * 86_400)

    # Ana uses github from her list. Her context sizes also name the
    # plugin server notion, which no list names and nobody calls.
    session("p1", "web", "ana@acme.com", at, [{"github", "get_issue", true, 400}])
    hooks("p1", "web", "ana@acme.com", at, ["github"], [])

    # A request on a model with a list price.
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "web")]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(DateTime.add(at, 30)),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", "p1"),
                    attr("user.email", "ana@acme.com"),
                    attr("request_id", "r-p1-priced"),
                    attr("model", "claude-sonnet-5-5")
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    server = fn name, bytes ->
      %{
        "name" => name,
        "listed_tools" => 2,
        "loaded_tools" => 0,
        "listed_bytes" => bytes,
        "loaded_bytes" => 0,
        "deferred" => false
      }
    end

    Ingest.hook(
      %{
        "session_id" => "p1",
        "hook_event_name" => "Stop",
        "geared_context" => %{
          "mcp_servers" => [server.("github", 4_000), server.("notion", 40_000)],
          "skills" => []
        }
      },
      %{"x-geared-agent" => "claude_code", "x-geared-time" => "#{DateTime.to_unix(at) + 60}"}
    )

    servers = Map.new(Mcp.page(filters()).servers, &{&1.server, &1})
    # 40,000 bytes are 10,000 tokens, in the priced request at $0.10 per
    # million cache read tokens.
    assert %{installed: 1, people: 0, context_cost: cost} = servers["notion"]
    assert_in_delta cost, 0.001, 1.0e-12
    assert Mcp.unused(filters()) == ["notion"]

    assert %{detail: detail, usd: usd} = Geared.Analytics.Trim.unused_toolset(filters())
    assert detail =~ "1 installed MCP server ran 0 times."
    assert_in_delta usd, cost, 1.0e-12
  end

  test "the last use comes from the weeks before the window" do
    now = DateTime.utc_now()
    old = DateTime.add(now, -20 * 86_400)

    session("l1", "web", "ana@acme.com", old, [{"linear", "issues", true, 400}])
    session("l2", "web", "ana@acme.com", DateTime.add(now, -3600), [{"github", "pr", true, 400}])
    hooks("l2", "web", "ana@acme.com", DateTime.add(now, -3600), ["linear", "github"], [])

    page = Mcp.page(%{since: DateTime.add(now, -7 * 86_400), until: now, teams: :all})
    servers = Map.new(page.servers, &{&1.server, &1})

    # linear has no use in the 7 days, but its last use is 20 days ago.
    assert %{sessions: 0, installed: 1} = servers["linear"]
    assert DateTime.diff(now, servers["linear"].last_used, :day) in 19..20
    assert [%{tool: "pr", last_used: %DateTime{}}] = page.tools

    # A window longer than 13 weeks reads its last uses from its start.
    session("l3", "web", "ana@acme.com", DateTime.add(now, -100 * 86_400), [
      {"grafana", "q", true, 9}
    ])

    long = Mcp.page(%{since: DateTime.add(now, -120 * 86_400), until: now, teams: :all})
    assert %{last_used: %DateTime{}} = Enum.find(long.servers, &(&1.server == "grafana"))
  end

  test "a window longer than a month has weekly buckets, and a long window has fewer bars" do
    until = DateTime.utc_now()
    window = &%{since: DateTime.add(until, -&1), until: until}

    assert Mcp.buckets(window.(3600)) == {1, 1}
    assert Mcp.buckets(window.(31 * 86_400)) == {1, 31}
    assert Mcp.buckets(window.(90 * 86_400)) == {7, 13}
    assert Mcp.buckets(window.(182 * 86_400)) == {7, 26}
    assert Mcp.buckets(window.(3 * 365 * 86_400)) == {49, 23}
  end
end
