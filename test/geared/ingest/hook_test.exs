defmodule Geared.Ingest.HookTest do
  use Geared.DataCase, async: true, group: :shared_keys

  alias Geared.{Ingest}
  alias Geared.Activity.Event
  alias Geared.Ingest.Hook

  # The shape that Claude Code 2.1 sends for a PostToolUse hook on Bash.
  defp claude_call(command, stdout) do
    %{
      "session_id" => "s1",
      "hook_event_name" => "PostToolUse",
      "tool_name" => "Bash",
      "tool_use_id" => "toolu_1",
      "tool_input" => %{"command" => command, "description" => "x"},
      "tool_response" => %{"stdout" => stdout, "stderr" => "", "interrupted" => false}
    }
  end

  @headers %{
    "x-geared-agent" => "claude_code",
    "x-geared-repo" => "git@github.com:acme/shop.git",
    "x-geared-head" => "a07bb86e93222e276ea5f7b40607a5ed925b2f96",
    "x-geared-team" => "platform"
  }

  test "keeps the commit SHA and repository of git commit, and no output" do
    body =
      claude_call(
        ~s(git add a && git commit -m "Add a"),
        "[main (root-commit) a07bb86] Add a secret-word\n"
      )

    assert [row] = Hook.rows(body, @headers)
    assert row.kind == "commit"

    assert row.data == %{
             "sha" => "a07bb86e93222e276ea5f7b40607a5ed925b2f96",
             "repo" => "acme/shop"
           }

    assert row.attributes["team.name"] == "platform"
    refute inspect(row) =~ "secret-word"
  end

  test "keeps the URL of gh pr create with the same key as the transcript import" do
    body = claude_call("gh pr create --fill", "https://github.com/acme/shop/pull/7\n")

    assert [
             %{
               kind: "pull_request",
               source_key: "claude_code:pr:toolu_1:https://github.com/acme/shop/pull/7"
             }
           ] =
             Hook.rows(body, @headers)
  end

  test "reads the SHA and the URL that a new client sends, and the output of an old client" do
    # What the client sends for the commit and the pull request lines of
    # tests/fixtures/claude_code_hooks.jsonl of geared-team/geared-cli, and what an older
    # client sent for the same commands. A pull request row has the tool
    # call ID in its key, so the old calls have other IDs.
    sent = %{
      "hook_event_name" => "PostToolUse",
      "prompt_id" => "p15",
      "permission_mode" => "default",
      "tool_name" => "Bash"
    }

    new = [
      Map.merge(sent, %{
        "session_id" => "new",
        "tool_use_id" => "toolu_16",
        "commit_sha" => "a07bb86"
      }),
      Map.merge(sent, %{
        "session_id" => "new",
        "tool_use_id" => "toolu_17",
        "pr_urls" => ["https://github.com/acme/shop/pull/7"]
      })
    ]

    old = [
      %{
        claude_call(~s(git commit -m "Add a"), "[main (root-commit) a07bb86] Add a\n")
        | "session_id" => "old",
          "tool_use_id" => "toolu_26"
      },
      %{
        claude_call("gh pr create --fill", "https://github.com/acme/shop/pull/7\n")
        | "session_id" => "old",
          "tool_use_id" => "toolu_27"
      }
    ]

    old = Enum.map(old, &Map.merge(&1, Map.take(sent, ["prompt_id", "permission_mode"])))
    assert Enum.map(new ++ old, &Ingest.hook(&1, @headers)) == [1, 1, 1, 1]

    rows =
      from(e in Event, order_by: [e.kind, e.id], select: {e.session_id, e.kind, e.data})
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &Tuple.delete_at(&1, 0))

    assert rows["new"] == rows["old"]

    assert [
             {"commit",
              %{"sha" => "a07bb86e93222e276ea5f7b40607a5ed925b2f96", "repo" => "acme/shop"}},
             {"pull_request",
              %{
                "url" => "https://github.com/acme/shop/pull/7",
                "repo" => "acme/shop",
                "number" => 7
              }}
           ] = rows["new"]

    # A value outside the shape of its field gives no row.
    odd =
      Map.merge(sent, %{
        "session_id" => "odd",
        "commit_sha" => "a07bb86 secret",
        "pr_urls" => ["https://example.com/acme/shop/pull/7", 7]
      })

    assert Ingest.hook(odd, @headers) == 0
  end

  test "keeps nothing from other commands, and nothing without a GitHub remote" do
    assert Hook.rows(claude_call("gh pr view 7", "https://github.com/acme/shop/pull/7"), @headers) ==
             []

    commit = claude_call("git commit -m x", "[main a07bb86] x")

    assert Hook.rows(commit, %{@headers | "x-geared-repo" => "git@gitlab.com:acme/shop.git"}) ==
             []
  end

  test "takes the team from the OpenTelemetry rows of the session when the hook has none" do
    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{
            "attributes" => [%{"key" => "team.name", "value" => %{"stringValue" => "data"}}]
          },
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "1795600000000000000",
                  "body" => %{"stringValue" => "claude_code.user_prompt"},
                  "attributes" => [%{"key" => "session.id", "value" => %{"stringValue" => "s1"}}]
                }
              ]
            }
          ]
        }
      ]
    })

    headers = Map.delete(@headers, "x-geared-team")
    assert Ingest.hook(claude_call("git commit -m x", "[main a07bb86] x"), headers) == 1

    assert [%{attributes: %{"team.name" => "data"}}] =
             Repo.all(from e in Event, where: e.kind == "commit")
  end

  test "a subagent call belongs to the root session and keeps the agent ID" do
    body = %{
      "session_id" => "root",
      "agent_id" => "thread-2",
      "tool_use_id" => "call_1",
      "tool_input" => %{"command" => "git commit -m x"},
      "tool_response" => "Exit code: 0\n[main a07bb86] x"
    }

    assert [%{session_id: "root", data: %{"repo" => "acme/shop", "agent_id" => "thread-2"}}] =
             Hook.rows(body, %{@headers | "x-geared-agent" => "codex"})
  end

  test "subagent starts and stops are rows, and a subagent turn end is not a turn end" do
    # The keys that the client forwards for these events.
    start = %{
      "session_id" => "s1",
      "hook_event_name" => "SubagentStart",
      "agent_id" => "a1",
      "agent_type" => "general-purpose"
    }

    assert [%{kind: "subagent_start", session_id: "s1", data: data}] = Hook.rows(start, @headers)

    assert data == %{
             "thread" => "subagent",
             "agent_id" => "a1",
             "agent_type" => "general-purpose",
             "repo" => "acme/shop"
           }

    stop = %{start | "hook_event_name" => "SubagentStop"}
    assert [%{kind: "subagent_stop", session_id: "s1"}] = Hook.rows(stop, @headers)

    # A Stop with an agent ID ends the turn of a subagent, not of the session.
    subagent_turn = %{
      "session_id" => "root",
      "hook_event_name" => "Stop",
      "agent_id" => "thread-2"
    }

    assert [%{kind: "subagent_stop", session_id: "root"}] =
             Hook.rows(subagent_turn, %{@headers | "x-geared-agent" => "codex"})
  end

  test "keeps the time of the event that the client sends, when it is plausible" do
    commit = claude_call("git commit -m x", "[main a07bb86] x")
    two_hours_ago = DateTime.add(DateTime.utc_now(), -7200) |> DateTime.to_unix()

    assert [%{time: time}] =
             Hook.rows(commit, Map.put(@headers, "x-geared-time", "#{two_hours_ago}"))

    assert DateTime.to_unix(time) == two_hours_ago

    # A new client sends milliseconds, and the same limits apply.
    millis = DateTime.to_unix(DateTime.utc_now(), :millisecond) - 7_200_123

    assert [%{time: time}] = Hook.rows(commit, Map.put(@headers, "x-geared-time", "#{millis}"))
    assert DateTime.to_unix(time, :millisecond) == millis

    old = DateTime.to_unix(DateTime.utc_now(), :millisecond) - 31 * 86_400_000
    assert [%{time: time}] = Hook.rows(commit, Map.put(@headers, "x-geared-time", "#{old}"))
    assert abs(DateTime.diff(time, DateTime.utc_now())) < 5

    future = DateTime.add(DateTime.utc_now(), 86_400) |> DateTime.to_unix()
    assert [%{time: time}] = Hook.rows(commit, Map.put(@headers, "x-geared-time", "#{future}"))
    assert abs(DateTime.diff(time, DateTime.utc_now())) < 5
  end

  test "a Stop event is a turn end, and SessionStart keeps only valid config hashes" do
    stop = %{"session_id" => "s1", "hook_event_name" => "Stop"}
    assert [%{kind: "turn_end", session_id: "s1"}] = Hook.rows(stop, @headers)

    start = %{
      "session_id" => "s1",
      "hook_event_name" => "SessionStart",
      "geared_config" => %{"CLAUDE.md" => "0123456789abcdef", "skills" => "not a hash"}
    }

    assert [%{kind: "session_config", data: %{"parts" => parts, "fingerprint" => fp}}] =
             Hook.rows(start, @headers)

    assert parts == %{"CLAUDE.md" => "0123456789abcdef"}
    assert byte_size(fp) == 12
  end

  test "SessionStart stores the installed skills, and adds the hash of older clients as a part" do
    skills = [
      %{"name" => "review", "scope" => "project"},
      %{"name" => "hello", "scope" => "project", "folder" => "hello-dir"},
      %{"name" => "deploy", "scope" => "personal", "folder" => "deploy"},
      %{"name" => "bad", "scope" => "other"},
      %{"name" => "", "scope" => "project"},
      %{"name" => "x\u0007" <> String.duplicate("y", 100), "scope" => "personal"},
      "not a map"
    ]

    new = %{
      "session_id" => "s1",
      "hook_event_name" => "SessionStart",
      "geared_config" => %{"CLAUDE.md" => "0123456789abcdef", "skills" => skills}
    }

    [%{data: data}] = Hook.rows(new, @headers)

    assert data["skills"] == [
             %{"name" => "deploy", "scope" => "personal"},
             %{"name" => "hello", "scope" => "project", "folder" => "hello-dir"},
             %{"name" => "review", "scope" => "project"},
             %{"name" => "x" <> String.duplicate("y", 63), "scope" => "personal"}
           ]

    # Older clients sent the FNV-1a hash of the sorted names. The same value
    # is in the client tests (tests/queue_test.rs of geared-team/geared-cli).
    three = Hook.rows(put_in(new, ["geared_config", "skills"], Enum.take(skills, 3)), @headers)
    assert [%{data: %{"parts" => %{"skills" => "9611a64aa83a1d7a"}}}] = three

    old = put_in(new, ["geared_config", "skills"], data["parts"]["skills"])
    [%{data: old_data}] = Hook.rows(old, @headers)
    assert old_data["fingerprint"] == data["fingerprint"]
    refute Map.has_key?(old_data, "skills")

    # A newer client with no skills sends an empty list: no part, but a list.
    empty = put_in(new, ["geared_config", "skills"], [])
    [%{data: empty_data}] = Hook.rows(empty, @headers)
    assert empty_data["skills"] == []
    refute Map.has_key?(empty_data["parts"], "skills")
  end

  test "SessionStart keeps the MCP servers, plugins and rule counts, and plugins and MCP servers change the fingerprint" do
    config = %{
      "CLAUDE.md" => "0123456789abcdef",
      "skills" => [
        %{"name" => "review", "scope" => "project"},
        %{"name" => "kit:pr", "scope" => "plugin"}
      ],
      "mcp_servers" => [
        %{"name" => "github", "scope" => "project"},
        %{"name" => "github", "scope" => "project"},
        %{"name" => "linear", "scope" => "user"},
        %{"name" => "x", "scope" => "elsewhere"},
        %{"name" => "", "scope" => "local"},
        "not a map"
      ],
      "plugins" => ["kit@tools", 7, ""],
      "rules" => %{"allow" => 12, "deny" => 1}
    }

    start = fn config ->
      body = %{
        "session_id" => "s1",
        "hook_event_name" => "SessionStart",
        "geared_config" => config
      }

      [%{data: data}] = Hook.rows(body, @headers)
      data
    end

    data = start.(config)

    assert data["mcp_servers"] == [
             %{"name" => "github", "scope" => "project"},
             %{"name" => "linear", "scope" => "user"}
           ]

    assert data["plugins"] == ["kit@tools"]
    assert data["rules"] == %{"allow" => 12, "deny" => 1}
    # A plugin skill keeps its scope.
    assert %{"name" => "kit:pr", "scope" => "plugin"} in data["skills"]

    assert Map.keys(data["parts"]) |> Enum.sort() == [
             "CLAUDE.md",
             "MCP servers",
             "plugins",
             "skills"
           ]

    # The skills part leaves out plugin skills, and empty lists add no part,
    # so an update of the client without MCP servers or plugins keeps the
    # fingerprint of an older client.
    older = start.(%{"CLAUDE.md" => "0123456789abcdef", "skills" => [hd(config["skills"])]})
    plain = start.(%{config | "mcp_servers" => [], "plugins" => []})
    assert plain["fingerprint"] == older["fingerprint"]
    refute Map.has_key?(older, "mcp_servers")

    # More allow rules do not change the fingerprint, a new MCP server does.
    assert start.(put_in(config, ["rules", "allow"], 13))["fingerprint"] == data["fingerprint"]

    more = Map.update!(config, "mcp_servers", &[%{"name" => "sentry", "scope" => "local"} | &1])
    refute start.(more)["fingerprint"] == data["fingerprint"]

    assert start.(Map.put(config, "rules", %{"allow" => -1, "deny" => 0}))["rules"] == nil
  end

  test "SessionStart keeps 100 project and personal skills next to the plugin skills" do
    own = for i <- 1..120, do: %{"name" => "own-#{i}", "scope" => "personal"}
    plugin = for i <- 1..120, do: %{"name" => "a:#{i}", "scope" => "plugin"}

    body = %{
      "session_id" => "s1",
      "hook_event_name" => "SessionStart",
      "geared_config" => %{"skills" => plugin ++ own}
    }

    [%{data: data}] = Hook.rows(body, @headers)

    assert Enum.frequencies_by(data["skills"], & &1["scope"]) == %{
             "personal" => 100,
             "plugin" => 100
           }
  end

  test "the repository of a newer client has no URL, and reads as the remote of an older one" do
    assert Hook.github_repo("github.com/acme/api") == "acme/api"
    assert Hook.github_repo("gitlab.com/acme/api") == nil
  end

  test "SessionStart keeps the lengths of a skill, capped, and only when valid" do
    skills = [
      %{
        "name" => "big",
        "scope" => "project",
        "description_bytes" => 250_000,
        "body_bytes" => 3_000_000
      },
      %{"name" => "none", "scope" => "project"},
      %{
        "name" => "negative",
        "scope" => "project",
        "description_bytes" => -1,
        "body_bytes" => -5
      },
      %{
        "name" => "text",
        "scope" => "project",
        "description_bytes" => "120",
        "body_bytes" => 1.5
      },
      %{"name" => "zero", "scope" => "personal", "description_bytes" => 0, "body_bytes" => 0},
      %{"name" => "body", "scope" => "personal", "body_bytes" => 4_200}
    ]

    assert Hook.installed_skills(skills) == [
             %{
               "name" => "big",
               "scope" => "project",
               "description_bytes" => 100_000,
               "body_bytes" => 1_000_000
             },
             %{"name" => "body", "scope" => "personal", "body_bytes" => 4_200},
             %{"name" => "negative", "scope" => "project"},
             %{"name" => "none", "scope" => "project"},
             %{"name" => "text", "scope" => "project"},
             %{
               "name" => "zero",
               "scope" => "personal",
               "description_bytes" => 0,
               "body_bytes" => 0
             }
           ]
  end

  test "SessionStart keeps at most 100 installed skills" do
    skills = for i <- 1..150, do: %{"name" => "skill-#{1000 + i}", "scope" => "personal"}
    assert length(Hook.installed_skills(skills)) == 100
    assert hd(Hook.installed_skills(skills))["name"] == "skill-1001"
  end

  test "stores no unknown key of a hook body" do
    body = %{
      "session_id" => "s1",
      "hook_event_name" => "Stop",
      "transcript" => "secret-word",
      "extra" => %{"prompt" => "secret-word"}
    }

    assert Ingest.hook(body, @headers) == 1
    [row] = Repo.all(Event)
    refute JSON.encode!(Map.take(row, [:attributes, :data])) =~ "secret-word"
  end

  test "a turn end keeps the number of background tasks, also from the list of old clients" do
    stop = %{"session_id" => "s1", "hook_event_name" => "Stop"}
    tasks = [%{"id" => "a1", "status" => "running"}, %{"id" => "a2", "status" => "running"}]

    for {value, count} <- [{3, 3}, {tasks, 2}, {nil, 0}] do
      assert [%{data: %{"background_tasks" => ^count}}] =
               Hook.rows(Map.put(stop, "background_tasks", value), @headers)
    end
  end

  test "a prompt keeps its ID and origin, and two prompts in one second keep two rows" do
    prompt = fn id, origin ->
      %{
        "session_id" => "s1",
        "hook_event_name" => "UserPromptSubmit",
        "prompt_id" => id,
        "prompt_origin" => origin,
        "prompt_length" => 40
      }
    end

    assert [%{kind: "turn_start", source_key: key_a, data: data}] =
             Hook.rows(prompt.("p-a", "human"), @headers)

    # Every row keeps the GitHub repository of the folder.
    assert data == %{
             "prompt_length" => 40,
             "prompt_id" => "p-a",
             "prompt_origin" => "human",
             "repo" => "acme/shop"
           }

    assert [%{source_key: key_b}] = Hook.rows(prompt.("p-b", "agent"), @headers)
    assert key_a != key_b
  end

  test "keeps the fixed-value fields of each event and drops unknown values" do
    headers =
      @headers
      |> Map.delete("x-geared-repo")
      |> Map.put("x-geared-time", "#{System.os_time(:second)}")

    post = fn event, fields ->
      Ingest.hook(Map.merge(%{"session_id" => "f1", "hook_event_name" => event}, fields), headers)
    end

    post.("UserPromptSubmit", %{
      "prompt_id" => "p1",
      "prompt_origin" => "human",
      "prompt_length" => 12,
      "own_length" => "1-19",
      "paste_ratio" => "high",
      "paste_estimated" => false,
      "structure" => ["stack_trace", "url"],
      "ack" => "none",
      "permission_mode" => "plan",
      "turn_id" => "t1"
    })

    post.("Stop", %{
      "prompt_id" => "p1",
      "ended_with_question" => true,
      "session_crons" => 1,
      "background_tasks" => 0,
      "permission_mode" => "sideways",
      "status" => "maybe"
    })

    post.("Notification", %{"notification_type" => "idle_prompt", "prompt" => "secret"})
    post.("Interrupt", %{"turn_id" => "t1", "ack" => "continue"})

    rows =
      Repo.all(from e in Event, where: e.session_id == "f1", order_by: e.id)
      |> Map.new(&{&1.kind, &1.data})

    assert rows["turn_start"] == %{
             "prompt_id" => "p1",
             "prompt_origin" => "human",
             "prompt_length" => 12,
             "own_length" => "1-19",
             "paste_ratio" => "high",
             "paste_estimated" => false,
             "structure" => ["stack_trace", "url"],
             "ack" => "none",
             "permission_mode" => "plan",
             "turn_id" => "t1"
           }

    # An unknown permission mode and status are dropped.
    assert rows["turn_end"] == %{
             "prompt_id" => "p1",
             "ended_with_question" => true,
             "session_crons" => 1,
             "background_tasks" => 0
           }

    assert rows["notification"] == %{"notification_type" => "idle_prompt"}
    # A field of another event is not kept.
    assert rows["interrupt"] == %{"turn_id" => "t1"}

    # A structure list with an unknown value is dropped whole.
    assert [%{data: data}] =
             Hook.rows(
               %{
                 "session_id" => "f1",
                 "hook_event_name" => "UserPromptSubmit",
                 "structure" => ["diff", "prose"]
               },
               @headers
             )

    refute Map.has_key?(data, "structure")
  end

  test "Cursor sends the conversation, the command and the person at the top level" do
    cursor = %{
      "conversation_id" => "c1",
      "hook_event_name" => "afterShellExecution",
      "command" => "git commit -m x",
      "output" => "[main a07bb86] x",
      "user_email" => "ana@acme.dev"
    }

    headers = %{@headers | "x-geared-agent" => "cursor"}

    assert [
             %{
               kind: "commit",
               agent: "cursor",
               session_id: "c1",
               attributes: %{"user.email" => "ana@acme.dev"}
             }
           ] =
             Hook.rows(cursor, headers)

    assert [%{kind: "turn_end"}] =
             Hook.rows(%{"conversation_id" => "c1", "hook_event_name" => "stop"}, headers)
  end

  test "an OpenCode Usage event is a priced model request" do
    usage = %{
      "session_id" => "o1",
      "hook_event_name" => "Usage",
      "message_id" => "m1",
      "model" => "claude-sonnet-5-5",
      "tokens" => %{
        "input" => 10,
        "output" => 20,
        "reasoning" => 5,
        "cache" => %{"read" => 300, "write" => 40}
      },
      "cost" => 0.012
    }

    assert [
             %{
               kind: "request",
               source_key: "opencode:request:m1",
               data: %{"cost_usd" => 0.012, "cache_read_tokens" => 300, "output_tokens" => 20}
             }
           ] = Hook.rows(usage, %{@headers | "x-geared-agent" => "opencode"})
  end

  test "github_repo reads SSH and HTTPS remotes" do
    assert Hook.github_repo("https://github.com/acme/shop.git") == "acme/shop"
    assert Hook.github_repo("ssh://git@github.com/acme/shop") == "acme/shop"
    assert Hook.github_repo("https://gitlab.com/acme/shop.git") == nil
  end

  # The bodies that geared-cli queues for the turn end of
  # tests/fixtures/claude_code_transcript.jsonl and the session end of
  # tests/fixtures/codex_rollout.jsonl, from `geared::queue_event`.
  @claude_context ~S({"session_id":"s1","hook_event_name":"Stop","geared_context":{"mcp_servers":[{"name":"docs","listed_tools":2,"loaded_tools":1,"listed_bytes":35,"loaded_bytes":173,"deferred":true},{"name":"notes","listed_tools":1,"loaded_tools":0,"listed_bytes":200,"loaded_bytes":0,"deferred":false},{"name":"acme__wiki","listed_tools":1,"loaded_tools":0,"listed_bytes":24,"loaded_bytes":0,"deferred":true}],"skills":[{"name":"gamma","listed_bytes":1547},{"name":"beta","listed_bytes":72},{"name":"epsilon","listed_bytes":45},{"name":"delta","listed_bytes":32},{"name":"alpha","listed_bytes":28}]}})
  @codex_context ~S({"session_id":"s1","hook_event_name":"SessionEnd","geared_context":{"mcp_servers":[{"name":"docs","listed_tools":0,"loaded_tools":1,"listed_bytes":46,"loaded_bytes":147,"deferred":true},{"name":"acme__wiki","listed_tools":0,"loaded_tools":1,"listed_bytes":32,"loaded_bytes":78,"deferred":true},{"name":"plain","listed_tools":0,"loaded_tools":0,"listed_bytes":15,"loaded_bytes":0,"deferred":true}],"skills":[{"name":"team:review","listed_bytes":85},{"name":"alpha","listed_bytes":81}]}})

  defp contexts do
    Repo.all(
      from c in "session_contexts",
        select: {c.session_id, c.agent, c.mcp_servers, c.skills},
        order_by: c.session_id
    )
  end

  test "turn ends and session ends store the context sizes of the session, and the latest send wins" do
    base = DateTime.to_unix(DateTime.utc_now()) - 3600
    at = fn s -> Map.put(@headers, "x-geared-time", "#{base + s}") end
    claude = JSON.decode!(@claude_context)

    assert Ingest.hook(claude, at.(100)) == 1
    [{"s1", "claude_code", servers, skills}] = contexts()
    assert Enum.map(servers, & &1["name"]) == ["docs", "notes", "acme__wiki"]
    assert hd(servers) == hd(claude["geared_context"]["mcp_servers"])
    assert hd(skills) == %{"name" => "gamma", "listed_bytes" => 1547}

    # The event keeps no copy.
    assert [%{kind: "turn_end", data: data}] = Repo.all(Event)
    refute Map.has_key?(data, "geared_context")

    # A later send replaces the row. An older send that arrives late does not.
    later =
      put_in(claude, ["geared_context", "skills"], [%{"name" => "gamma", "listed_bytes" => 9}])

    older =
      put_in(claude, ["geared_context", "skills"], [%{"name" => "old", "listed_bytes" => 1}])

    Ingest.hook(later, at.(200))
    Ingest.hook(older, at.(150))
    assert [{"s1", _, _, [%{"name" => "gamma", "listed_bytes" => 9}]}] = contexts()

    # Two sends of one session in one batch: the latest wins.
    codex = JSON.decode!(@codex_context) |> Map.put("session_id", "c1")
    headers = Map.put(@headers, "x-geared-agent", "codex")
    first = Ingest.prepare_hook(codex, Map.put(headers, "x-geared-time", "#{base + 300}"), %{})

    second =
      codex
      |> put_in(["geared_context", "skills"], [])
      |> Ingest.prepare_hook(Map.put(headers, "x-geared-time", "#{base + 400}"), %{})

    assert Ingest.store([second, first]) == []
    assert [{"c1", "codex", [%{"name" => "docs"} | _], []}, _] = contexts()
  end

  test "context sizes with one invalid part are dropped whole" do
    good = JSON.decode!(@claude_context)["geared_context"]
    server = hd(good["mcp_servers"])
    with_server = fn s -> %{good | "mcp_servers" => [s]} end

    assert Hook.context(good) == good
    assert Hook.context(Map.put(good, "extra", 1)) == good
    assert Hook.context(with_server.(Map.put(server, "path", "/home"))) == with_server.(server)

    # The boundaries: 50 servers, 200 skills, names of 1 to 64 characters,
    # counts from 0.
    servers = fn n -> for i <- 1..n, do: %{server | "name" => "s#{i}"} end
    skills = fn n -> for i <- 1..n, do: %{"name" => "k#{i}", "listed_bytes" => 0} end
    assert Hook.context(%{good | "mcp_servers" => servers.(50)})
    refute Hook.context(%{good | "mcp_servers" => servers.(51)})
    assert Hook.context(%{good | "skills" => skills.(200)})
    refute Hook.context(%{good | "skills" => skills.(201)})
    assert Hook.context(with_server.(%{server | "name" => String.duplicate("é", 64)}))
    refute Hook.context(with_server.(%{server | "name" => String.duplicate("é", 65)}))
    refute Hook.context(with_server.(%{server | "name" => ""}))
    assert Hook.context(with_server.(%{server | "listed_bytes" => 0}))
    refute Hook.context(with_server.(%{server | "listed_bytes" => -1}))
    refute Hook.context(with_server.(%{server | "loaded_tools" => 1.5}))
    refute Hook.context(with_server.(%{server | "deferred" => "true"}))
    refute Hook.context(with_server.(Map.delete(server, "loaded_bytes")))
    refute Hook.context(%{good | "skills" => [%{"name" => "x", "listed_bytes" => "9"}]})
    refute Hook.context(Map.delete(good, "skills"))

    # The turn end still stores, without the sizes.
    bad = put_in(JSON.decode!(@claude_context), ["geared_context", "skills"], "x")
    assert Ingest.hook(bad, @headers) == 1
    assert contexts() == []
  end

  test "a Codex exec call with MCP tools gives one row for each tool, next to the exec row" do
    exec = %{
      "session_id" => "c-s1",
      "hook_event_name" => "PostToolUse",
      "tool_use_id" => "call_1",
      "tool_name" => "exec",
      "tool_input_bytes" => 150,
      "tool_result_bytes" => 6,
      "mcp_tools" => %{"mcp__docs__search" => 2}
    }

    headers = Map.put(@headers, "x-geared-agent", "codex")

    assert [
             %{
               source_key: "codex:tool_size:call_1",
               data: %{"tool" => "exec", "result_bytes" => 6}
             },
             %{source_key: "codex:tool_size:call_1:mcp__docs__search", data: data}
           ] = Hook.rows(exec, headers)

    assert %{"tool" => "mcp__docs__search", "references" => 2, "exec_call" => "call_1"} = data
    refute Map.has_key?(data, "result_bytes")

    # Only an exec call.
    assert [_] = Hook.rows(%{exec | "tool_name" => "Bash"}, headers)

    # The boundaries: 50 names, 200 bytes, the name rule, positive counts.
    names = fn n -> Map.new(1..n, &{"mcp__s__t#{&1}", 1}) end
    assert map_size(Hook.exec_tools(names.(50))) == 50
    assert Hook.exec_tools(names.(51)) == %{}
    long = "mcp__" <> String.duplicate("a", 195)
    assert Hook.exec_tools(%{long => 1}) == %{long => 1}
    assert Hook.exec_tools(%{(long <> "a") => 1}) == %{}

    for bad <- [
          %{"mcp__my-notes__list" => 1},
          %{"docs__search" => 1},
          %{"mcp__" => 1},
          %{"mcp__docs__search\n" => 1},
          %{"mcp__docs__search" => 0},
          %{"mcp__docs__search" => 1.0},
          %{"mcp__docs__search" => 1, "mcp__x y" => 1},
          ["mcp__docs__search"]
        ] do
      assert Hook.exec_tools(bad) == %{}, inspect(bad)
    end
  end

  test "Claude failures and compactions exclude error details, instructions and summaries" do
    for {event, kind, data} <- [
          {"StopFailure", "turn_end", %{"status" => "failed", "error" => "server_error"}},
          {"PreCompact", "compaction_start", %{"trigger" => "manual"}},
          {"PostCompact", "compaction_end", %{"trigger" => "manual"}}
        ] do
      body = %{
        "session_id" => "s",
        "hook_event_name" => event,
        "error" => "server_error",
        "trigger" => "manual",
        "compact_summary" => "secret",
        "custom_instructions" => "secret",
        "last_assistant_message" => "secret",
        "error_details" => "secret"
      }

      assert [%{kind: ^kind, data: ^data}] = Hook.rows(body, %{"x-geared-agent" => "claude_code"})
    end
  end
end
