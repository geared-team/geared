defmodule Geared.Ingest.Hook do
  @moduledoc """
  Reads the JSON that a Claude Code or Codex PostToolUse hook sends after a
  shell command.

  Geared keeps two facts and drops the rest of the JSON:

  - The pull request URL of `gh pr create`.
  - The commit SHA and the repository after `git commit`.

  Every row also keeps the GitHub repository of `x-geared-repo` as `repo`,
  so the first row of a session (`SessionStart`) gives the repository where
  the session started (`Geared.Analytics.Delivery`).

  The client sends them as `pr_urls` and `commit_sha`, and the command and
  its output stay on the machine. Older clients sent the command and its
  output, and Geared reads the facts from them (`shell_facts/3`).

  The hook command adds headers that the JSON does not have:

  - `x-geared-device-id` and `x-geared-hostname`: installation ID and host name.
  - `x-geared-client-version`: the CLI version.
  - `x-geared-last-error` and `x-geared-error-time`: the last delivery error code and time.
  - `x-geared-agent`: `claude_code` or `codex`.
  - `x-geared-repo`: the `origin` remote of the repository. The client
    sends it as `host/owner/name`, without a user name, a token or a path.
    Older clients sent the remote URL. `github_repo/1` reads both.
  - `x-geared-head`: the SHA of `HEAD` after the command.
  - `x-geared-team`: the team, the same as `team.name` in the OpenTelemetry
    resource attributes.
  - `x-geared-time`: the time of the event in Unix milliseconds. Older
    clients send Unix seconds, and Geared reads a value under 10^11 as
    seconds. The client sets it when it queues the event, so a late event
    keeps its time.

  Three lifecycle events also count:

  - `Stop`: the end of a turn, for the time that agents wait for a person.
    `background_tasks` is the number of tasks that still run, so the agent
    still works.
  - `UserPromptSubmit`: the start of a turn, with `prompt_id` and
    `prompt_origin` (`Geared.Analytics.Timing`).
  - `SessionStart`: hashes of the configuration files that the client sends
    in `geared_config`, for comparing configurations, the names, scopes
    and lengths of the installed skills (`installed_skills/1`), and the
    names of the MCP servers and plugins and the rule counts of Claude Code
    (`toolset/1`).

  `Stop` and `SessionEnd` of Claude Code and Codex can carry
  `geared_context`: the context sizes of the session so far, which the
  client reads from the transcript (`context/1`). The turn end or session
  end row keeps them in `data`, and `Geared.Ingest` moves them to
  `session_contexts`.

  Other lifecycle events are signal rows (`Geared.Activity.Event.signals/0`):
  `notification`, `permission_request`, `tool_failure`, `session_end`,
  `interrupt` and `agent_response`. They do not change the times of turns,
  prompts or sessions. The turn rows read them only for the features of a
  turn (`Geared.Rollups`).

  The client sends only fixed values: lengths, counts, flags, IDs and
  values from a short list. Geared keeps each field only when its value is
  in the value set of `fields/2`, and drops the rest. The one exception is
  the names of a session start: the skill, MCP server and plugin names that
  a person chose, with caps on their length and number, and the lengths of
  each description and skill text, never the content of a skill.

  A subagent belongs to the session of its main thread: Claude Code and
  Codex send that session ID in `session_id`, and the subagent in
  `agent_id`. The rows of a subagent keep `agent_id` in `data`
  (`Geared.Ingest.Normalize.thread/1`). `SubagentStart` and `SubagentStop`
  are rows too, and a turn end with an `agent_id` is a `subagent_stop`, not
  a `turn_end` of the session. In Codex, `agent_id` is the thread ID, which
  OpenTelemetry sends as the session ID of the thread
  (`Geared.Activity.SessionFacts`).
  """

  alias Geared.Activity.Command
  alias Geared.Ingest.Normalize

  @agents ~w(claude_code codex gemini_cli cursor opencode)
  @turn_ends ["Stop", "StopFailure", "stop", "AfterAgent", "session.idle"]
  @session_starts ["SessionStart", "sessionStart"]
  @turn_starts ["UserPromptSubmit", "BeforeAgent", "beforeSubmitPrompt"]
  @subagent_starts ["SubagentStart"]
  @subagent_stops ["SubagentStop"]
  @session_ends ["SessionEnd", "sessionEnd"]
  @tool_failures ["PostToolUseFailure", "postToolUseFailure"]

  # The fields of each group of events, with their value sets.
  # `is_background_agent` comes from the Cursor `sessionStart` and
  # `sessionEnd` hooks: a background agent runs without a person
  # (`Geared.Activity.SessionFacts`).
  @every [
    permission_mode: {:in, ~w(default plan acceptEdits auto dontAsk bypassPermissions other)},
    turn_id: :id,
    is_background_agent: :boolean
  ]
  @prompt [
    prompt_length: :count,
    prompt_id: :id,
    prompt_origin: {:in, ~w(human agent cross_session task)},
    own_length: {:in, ~w(0 1-19 20-99 100-499 500-1999 2000+)},
    paste_ratio: {:in, ~w(none low high)},
    paste_estimated: :boolean,
    structure: {:subset, ~w(code_block stack_trace diff url file_path)},
    ack: {:in, ~w(none continue approve retry)},
    generation_id: :id
  ]
  @response [
    prompt_id: :id,
    ended_with_question: :boolean,
    session_crons: :count,
    status: {:in, ~w(completed aborted error other)},
    generation_id: :id
  ]
  @failure [
    error:
      {:in,
       ~w(rate_limit authentication_failed oauth_org_not_allowed account_on_hold billing_error invalid_request model_not_found server_error max_output_tokens cloud_credential_error unknown)}
  ]
  @notification [
    notification_type:
      {:in,
       ~w(permission_prompt idle_prompt elicitation_dialog agent_needs_input agent_completed ToolPermission other)}
  ]

  @doc "The activity rows for one hook call. `headers` is a map with lowercase names."
  # Cursor names the session `conversation_id`, and sends the command and
  # its output at the top level.
  def rows(%{"conversation_id" => id} = body, headers) when not is_map_key(body, "session_id"),
    do: rows(Map.put(body, "session_id", id), headers)

  def rows(%{"session_id" => session} = body, headers) when is_binary(session) do
    command = command(body["tool_input"]) || command(body)
    output = output(body["tool_response"] || body["output"])
    agent = if headers["x-geared-agent"] in @agents, do: headers["x-geared-agent"]
    thread = Normalize.thread(body)
    time = event_time(headers["x-geared-time"])

    # A batch ID distinguishes two hooks in the same millisecond. Keep
    # native call and prompt IDs when the agent supplies them.
    at = headers[:event_id] || DateTime.to_unix(time, :millisecond)

    # Cursor sends no tool call ID, but a generation ID for each response.
    call =
      body["tool_use_id"] || body["generation_id"] ||
        "#{session}:#{at}"

    base = %{
      agent: agent,
      session_id: session,
      time: time,
      attributes:
        team(headers["x-geared-team"])
        |> Map.merge(person(body["user_email"]))
        |> Map.put("host.name", headers["x-geared-hostname"])
        |> Map.reject(fn {_, v} -> is_nil(v) end),
      data:
        thread
        |> Map.merge(fields(body, @every))
        |> Map.merge(repo(headers))
        |> Map.merge(device(headers))
    }

    event = body["hook_event_name"]

    cond do
      event in @subagent_starts ->
        [
          row(
            base,
            "subagent_start",
            "#{agent}:subagent_start:#{thread["agent_id"]}",
            own_session(agent)
          )
        ]

      event in @subagent_stops or (event in @turn_ends and is_map_key(thread, "agent_id")) ->
        [
          row(
            base,
            "subagent_stop",
            "#{agent}:subagent_stop:#{thread["agent_id"]}:#{at}",
            own_session(agent)
          )
        ]

      event == "StopFailure" and agent == "claude_code" ->
        data = Map.put(fields(body, @failure), "status", "failed")
        [row(base, "turn_end", "#{agent}:turn_end:#{session}:#{at}", data)]

      event in @turn_ends ->
        [
          row(
            base,
            "turn_end",
            "#{agent}:turn_end:#{session}:#{at}",
            body |> response() |> put_context(body["geared_context"])
          )
        ]

      event == "afterAgentResponse" ->
        [row(base, "agent_response", "#{agent}:agent_response:#{call}", response(body))]

      event in @session_starts ->
        config_rows(base, body["geared_config"])

      # The client keeps the features of the prompt, never its text.
      event in @turn_starts ->
        data = fields(body, @prompt)

        [
          row(
            base,
            "turn_start",
            "#{agent}:turn_start:#{session}:#{data["prompt_id"] || at}",
            data
          )
        ]

      event == "Notification" ->
        [
          row(
            base,
            "notification",
            "#{agent}:notification:#{session}:#{at}",
            fields(body, @notification)
          )
        ]

      event == "PermissionRequest" ->
        [row(base, "permission_request", "#{agent}:permission_request:#{call}", tool(body))]

      event in @tool_failures ->
        data =
          body
          |> tool()
          |> Map.merge(fields(body, is_interrupt: :boolean, tool_use_id: :id))
          |> rename("tool_use_id", "call_id")

        [row(base, "tool_failure", "#{agent}:tool_failure:#{call}", data)]

      event in @session_ends ->
        [
          row(
            base,
            "session_end",
            "#{agent}:session_end:#{session}:#{at}",
            put_context(%{}, body["geared_context"])
          )
        ]

      event == "Interrupt" ->
        data =
          if agent == "claude_code" do
            fields(body,
              source: {:in, ~w(user system session)},
              reason: {:in, ~w(stop permission_denied rewind other)}
            )
          else
            %{}
          end

        [row(base, "interrupt", "#{agent}:interrupt:#{session}:#{at}", data)]

      event in ~w(PreCompact PostCompact) and agent in ~w(codex claude_code) ->
        kind = if event == "PreCompact", do: "compaction_start", else: "compaction_end"

        [
          row(
            base,
            kind,
            "#{agent}:#{kind}:#{session}:#{at}",
            fields(body, trigger: {:in, ~w(manual auto)})
          )
        ]

      # A tool call that the client reduced to its sizes.
      is_integer(body["tool_result_bytes"]) ->
        [
          row(base, "tool_size", "#{agent}:tool_size:#{call}", %{
            "tool" => body["tool_name"],
            "input_bytes" => body["tool_input_bytes"],
            "result_bytes" => body["tool_result_bytes"]
          })
          | exec_rows(base, call, body)
        ]

      event == "Usage" ->
        usage_rows(base, body)

      true ->
        {sha, links} = shell_facts(body, command, output)

        case pr_rows(base, call, links) ++ commit_rows(base, sha, headers) do
          [] -> tool_metadata(base, body)
          rows -> rows
        end
    end
  end

  def rows(_body, _headers), do: []

  # The client can strip a shell call down to its name and ID without
  # finding a verified commit or pull request. Its byte counts are unknown.
  defp tool_metadata(base, %{"hook_event_name" => "PostToolUse", "tool_use_id" => id} = body)
       when is_binary(id) and id != "" and not is_map_key(body, "tool_input") and
              not is_map_key(body, "tool_response") do
    case tool(body) do
      %{"tool" => _} = data ->
        [row(base, "tool_metadata", "#{base.agent}:tool_metadata:#{base.session_id}:#{id}", data)]

      _ ->
        []
    end
  end

  defp tool_metadata(_, _), do: []

  # A Codex `exec` call runs code that calls MCP tools, so the hooks name
  # the tool `exec`. The client sends the MCP tools of the code in
  # `mcp_tools` (`exec_tools/1`). Each one is a `tool_size` row of its own
  # name, so it counts as a use of its MCP server the same as a Claude Code
  # hook row. The row has no sizes: the sizes belong to the `exec` row.
  defp exec_rows(base, call, %{"tool_name" => "exec", "mcp_tools" => tools}) do
    for {name, n} <- exec_tools(tools) do
      row(base, "tool_size", "#{base.agent}:tool_size:#{call}:#{name}", %{
        "tool" => name,
        "references" => n,
        "exec_call" => call
      })
    end
  end

  defp exec_rows(_base, _call, _body), do: []

  @max_exec_tools 50

  @doc """
  The MCP tools of a Codex `exec` call, from `mcp_tools` of the client: a
  map from a tool name to the number of references to it in the code. A
  name matches `mcp__` and letters, digits and `_`, with at most 200 bytes,
  and a count is a positive integer. At most #{@max_exec_tools} names. An
  empty map when one entry is not valid, so Geared keeps all of a call or
  none of it.
  """
  def exec_tools(tools) when is_map(tools) and map_size(tools) <= @max_exec_tools do
    if Enum.all?(tools, &exec_tool?/1), do: tools, else: %{}
  end

  def exec_tools(_tools), do: %{}

  defp exec_tool?({name, n}),
    do:
      is_binary(name) and byte_size(name) <= 200 and name =~ ~r/\Amcp__[A-Za-z0-9_]+\z/ and
        is_integer(n) and n > 0

  defp put_context(data, context) do
    case context(context) do
      nil -> data
      valid -> Map.put(data, "geared_context", valid)
    end
  end

  @max_context_servers 50
  @max_context_skills 200
  @max_context_name 64
  @max_context_value 1_000_000_000
  @server_counts ~w(listed_tools loaded_tools listed_bytes loaded_bytes)

  @doc """
  The context sizes of a turn end or a session end, from `geared_context`
  of the client: `mcp_servers`, a list of at most #{@max_context_servers}
  maps with `name`, the counts #{Enum.join(@server_counts, ", ")} and the
  flag `deferred`, and `skills`, a list of at most #{@max_context_skills}
  maps with `name` and `listed_bytes`. A name has 1 to #{@max_context_name}
  characters. A count or a size is an integer from 0 to
  #{@max_context_value}. Other keys are dropped. Nil when one part is not
  valid, so Geared keeps all of a send or none of it.
  """
  def context(%{"mcp_servers" => servers, "skills" => skills})
      when is_list(servers) and is_list(skills) and length(servers) <= @max_context_servers and
             length(skills) <= @max_context_skills do
    if Enum.all?(servers, &context_server?/1) and Enum.all?(skills, &context_skill?/1) do
      %{
        "mcp_servers" => Enum.map(servers, &Map.take(&1, ["name", "deferred" | @server_counts])),
        "skills" => Enum.map(skills, &Map.take(&1, ["name", "listed_bytes"]))
      }
    end
  end

  def context(_context), do: nil

  defp context_server?(%{"name" => name, "deferred" => deferred} = server)
       when is_boolean(deferred),
       do: context_name?(name) and Enum.all?(@server_counts, &context_value?(server[&1]))

  defp context_server?(_server), do: false

  defp context_skill?(%{"name" => name, "listed_bytes" => bytes}),
    do: context_name?(name) and context_value?(bytes)

  defp context_skill?(_skill), do: false

  defp context_name?(name),
    do: is_binary(name) and String.valid?(name) and String.length(name) in 1..@max_context_name

  defp context_value?(n), do: is_integer(n) and n in 0..@max_context_value

  # OpenCode reports tokens and cost for each assistant message. The Geared
  # plugin sends them as a `Usage` event.
  defp usage_rows(base, %{"message_id" => id} = body) when is_binary(id) do
    tokens = body["tokens"] || %{}
    cache = tokens["cache"] || %{}
    cost = body["cost"]

    data =
      %{
        "model" => body["model"],
        "input_tokens" => tokens["input"] || 0,
        "output_tokens" => tokens["output"] || 0,
        "reasoning_tokens" => tokens["reasoning"] || 0,
        "cache_read_tokens" => cache["read"] || 0,
        "cache_creation_tokens" => cache["write"] || 0,
        "cost_usd" => if(is_number(cost), do: cost * 1.0)
      }
      |> Map.reject(fn {_, v} -> is_nil(v) end)

    [row(base, "request", "#{base.agent}:request:#{id}", data)]
  end

  defp usage_rows(_base, _body), do: []

  # The client sends hashes of the configuration files, never their content,
  # the names of the installed skills (`installed_skills/1`) and, from
  # Claude Code, the toolset (`toolset/1`). An older client sent a hash of
  # the skill names in `skills`. A newer client sends the list, and Geared
  # adds a hash of the names as the `skills` part, so the fingerprint still
  # changes when the skills change. The MCP servers and the plugins add the
  # parts `MCP servers` and `plugins` the same way, named as
  # the pages show the parts. Each part is there only for a
  # list that is not empty, and the `skills` part leaves out plugin skills,
  # so a person whose configuration did not change keeps the fingerprint
  # after an update of the client. The rule counts are not in the
  # fingerprint: allow rules grow each time a person allows a command for
  # good.
  defp config_rows(base, %{} = config) when map_size(config) > 0 do
    skills = installed_skills(config["skills"])
    toolset = toolset(config)

    parts =
      config
      |> Map.filter(fn {k, v} -> is_binary(k) and is_binary(v) and v =~ ~r/\A[0-9a-f]{16}\z/ end)
      |> put_hash("skills", for(s <- skills || [], s["scope"] != "plugin", do: s["name"]))
      |> put_hash(
        "MCP servers",
        for(s <- toolset["mcp_servers"] || [], do: "#{s["scope"]}:#{s["name"]}")
      )
      |> put_hash("plugins", toolset["plugins"] || [])

    fingerprint =
      parts
      |> Enum.sort()
      |> Enum.map_join(";", fn {k, v} -> "#{k}=#{v}" end)
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)
      |> binary_part(0, 12)

    data = Map.merge(toolset, %{"fingerprint" => fingerprint, "parts" => parts})
    data = if is_list(skills), do: Map.put(data, "skills", skills), else: data

    [row(base, "session_config", "#{base.agent}:config:#{base.session_id}:#{fingerprint}", data)]
  end

  defp config_rows(_base, _parts), do: []

  defp put_hash(parts, _key, []), do: parts
  defp put_hash(parts, key, names), do: Map.put(parts, key, names_hash(names))

  @mcp_scopes ~w(project user local)
  @max_names 100
  @max_rules 100_000

  @doc """
  The toolset of a Claude Code session start, from the client: the fields
  that are valid of `mcp_servers` (`%{"name", "scope"}` maps with the scope
  `project`, `user` or `local`), `plugins` (names as `name@marketplace`)
  and `rules` (`%{"allow", "deny"}` counts). Names have the caps of the
  skill names, and each list keeps at most #{@max_names} entries, sorted. An
  older client sends none of them, so the map is empty.
  """
  def toolset(config) do
    mcp =
      if is_list(config["mcp_servers"]) do
        config["mcp_servers"]
        |> Enum.flat_map(fn
          %{"name" => name, "scope" => scope} when scope in @mcp_scopes ->
            name = skill_name(name)
            if name in [nil, ""], do: [], else: [%{"name" => name, "scope" => scope}]

          _ ->
            []
        end)
        |> Enum.uniq()
        |> Enum.sort_by(&{&1["name"], &1["scope"]})
        |> Enum.take(@max_names)
      end

    plugins =
      if is_list(config["plugins"]) do
        config["plugins"]
        |> Enum.map(&skill_name/1)
        |> Enum.reject(&(&1 in [nil, ""]))
        |> Enum.uniq()
        |> Enum.sort()
        |> Enum.take(@max_names)
      end

    rules =
      with %{"allow" => allow, "deny" => deny} <- config["rules"],
           true <- is_integer(allow) and allow >= 0 and is_integer(deny) and deny >= 0 do
        %{"allow" => min(allow, @max_rules), "deny" => min(deny, @max_rules)}
      else
        _ -> nil
      end

    %{"mcp_servers" => mcp, "plugins" => plugins, "rules" => rules}
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  @max_skills 100
  @max_skill_name 64
  @max_bytes %{"description_bytes" => 100_000, "body_bytes" => 1_000_000}
  @skill_scopes ~w(project personal plugin)

  @doc """
  The installed skills of a session start, from the `skills` list of the
  client: `%{"name", "scope"}` maps, with `"folder"` when the folder name
  differs from the name, and the lengths that the client sent as integers of
  0 or more: `"description_bytes"` (the description, at most
  #{@max_bytes["description_bytes"]}) and `"body_bytes"` (the skill text
  after the front matter, at most #{@max_bytes["body_bytes"]}). The scope is
  `project`, `personal` or `plugin`. A plugin skill has the name
  `plugin:skill`, as Claude Code reports its runs. A name loses its control
  characters and keeps at most #{@max_skill_name} characters. The list keeps at
  most #{@max_skills} project and personal skills and #{@max_names} plugin
  skills, the same caps as the client, so plugin skills never push out the
  others. An entry without a name or with another scope is dropped. Returns
  nil when the client sent no list (an older client sends a hash).
  """
  def installed_skills(skills) when is_list(skills) do
    skills
    |> Enum.flat_map(fn
      %{"name" => name, "scope" => scope} = skill when scope in @skill_scopes ->
        name = skill_name(name)
        folder = skill_name(skill["folder"])

        entry =
          for {key, max} <- @max_bytes,
              n = skill[key],
              is_integer(n) and n >= 0,
              into: %{"name" => name, "scope" => scope},
              do: {key, min(n, max)}

        entry = if folder in [nil, "", name], do: entry, else: Map.put(entry, "folder", folder)

        if name in [nil, ""], do: [], else: [entry]

      _ ->
        []
    end)
    |> Enum.uniq_by(&{&1["name"], &1["scope"]})
    |> Enum.sort_by(&{&1["name"], &1["scope"]})
    |> Enum.split_with(&(&1["scope"] != "plugin"))
    |> then(fn {own, plugin} -> Enum.take(own, @max_skills) ++ Enum.take(plugin, @max_names) end)
    |> Enum.sort_by(&{&1["name"], &1["scope"]})
  end

  def installed_skills(_skills), do: nil

  defp skill_name(name) when is_binary(name) do
    if String.valid?(name), do: clean_skill_name(name)
  end

  defp skill_name(_name), do: nil

  defp clean_skill_name(name) do
    name
    |> String.replace(~r/[[:cntrl:]]/u, "")
    |> String.slice(0, @max_skill_name)
    |> String.trim()
  end

  # The hash of the skill names that older clients sent: FNV-1a, 64 bits,
  # of the sorted names, one on each line.
  defp names_hash(names) do
    names
    |> Enum.sort()
    |> Enum.join("\n")
    |> fnv1a()
    |> Integer.to_string(16)
    |> String.downcase()
    |> String.pad_leading(16, "0")
  end

  defp fnv1a(bytes) do
    for <<b <- bytes>>, reduce: 0xCBF29CE484222325 do
      hash -> Bitwise.band(Bitwise.bxor(hash, b) * 0x100000001B3, 0xFFFFFFFFFFFFFFFF)
    end
  end

  # The short SHA of a commit and the links of a new pull request, from the
  # fields of the client, or from the command and its output of an older
  # client. The same rules check both shapes.
  defp shell_facts(body, _command, _output)
       when is_map_key(body, "commit_sha") or is_map_key(body, "pr_urls") do
    sha = body["commit_sha"]
    urls = if is_list(body["pr_urls"]), do: Enum.filter(body["pr_urls"], &is_binary/1), else: []

    {if(is_binary(sha) and sha =~ ~r/\A[0-9a-f]{7,40}\z/, do: sha),
     Command.pr_links(Enum.join(urls, "\n"))}
  end

  defp shell_facts(_body, command, output) do
    {if(Command.commit?(command), do: Command.commit_sha(output)),
     if(Command.pr_create?(command), do: Command.pr_links(output), else: [])}
  end

  defp pr_rows(base, call, links) do
    for link <- links do
      row(base, "pull_request", "#{base.agent}:pr:#{call}:#{link["url"]}", link)
    end
  end

  # HEAD after the command has the full SHA of the short SHA. When HEAD does
  # not start with the short SHA, the command made the commit in another
  # repository than the one in the repo header, so Geared does not store the
  # pair.
  defp commit_rows(base, short, headers) do
    with short when is_binary(short) <- short,
         repo when is_binary(repo) <- github_repo(headers["x-geared-repo"]),
         {:ok, sha} <- full_sha(short, headers["x-geared-head"]) do
      [
        row(base, "commit", "commit:#{repo}:#{sha}:#{base.session_id}", %{
          "sha" => sha,
          "repo" => repo
        })
      ]
    else
      _ -> []
    end
  end

  defp full_sha(short, head) when is_binary(head) do
    cond do
      not (head =~ ~r/\A[0-9a-f]{40}\z/) -> {:ok, short}
      String.starts_with?(head, short) -> {:ok, head}
      true -> :other_repo
    end
  end

  defp full_sha(short, _head), do: {:ok, short}

  defp row(base, kind, key, data) do
    Map.merge(base, %{
      source: "hook",
      source_key: key,
      name: "hook.#{kind}",
      kind: kind,
      data: Map.merge(base.data, data)
    })
  end

  # The fields in `specs` whose value is in their value set, with string
  # keys. A field with another value is dropped.
  defp fields(body, specs) do
    for {key, spec} <- specs,
        {key, value} <- [{Atom.to_string(key), body[Atom.to_string(key)]}],
        valid?(spec, value),
        into: %{},
        do: {key, value}
  end

  defp valid?({:in, set}, v), do: v in set
  defp valid?({:subset, set}, v), do: is_list(v) and Enum.all?(v, &(&1 in set))
  defp valid?(:boolean, v), do: is_boolean(v)
  defp valid?(:count, v), do: is_integer(v) and v >= 0
  defp valid?(:id, v), do: is_binary(v) and byte_size(v) in 1..200

  # The fields of a turn end or an agent response. Old clients sent the
  # list of background tasks, so `count/1` reads both shapes.
  defp response(body),
    do: Map.put(fields(body, @response), "background_tasks", count(body["background_tasks"]))

  # The tool name of a hook event, as `tool` like in the other rows.
  defp tool(body), do: body |> fields(tool_name: :id) |> rename("tool_name", "tool")

  defp rename(map, from, to) do
    case Map.pop(map, from) do
      {nil, map} -> map
      {value, map} -> Map.put(map, to, value)
    end
  end

  # The number of background tasks that still run at a turn end. Old
  # clients sent the list of tasks.
  defp count(n) when is_integer(n), do: n
  defp count(tasks) when is_list(tasks), do: length(tasks)
  defp count(_value), do: 0

  defp command(%{"command" => cmd}) when is_binary(cmd), do: cmd
  defp command(%{"command" => cmd}) when is_list(cmd), do: Enum.join(cmd, " ")
  defp command(%{"cmd" => cmd}), do: command(%{"command" => cmd})
  defp command(_input), do: nil

  # The shape of the tool response is different for each agent and tool, so
  # Geared reads every text value in it.
  defp output(text) when is_binary(text), do: text
  defp output(map) when is_map(map), do: map |> Map.values() |> Enum.map_join("\n", &output/1)
  defp output(list) when is_list(list), do: Enum.map_join(list, "\n", &output/1)
  defp output(_value), do: ""

  @doc """
  The `owner/name` of a GitHub remote URL, or nil for another host.

      iex> Geared.Ingest.Hook.github_repo("git@github.com:acme/api.git")
      "acme/api"
  """
  def github_repo(url) when is_binary(url) do
    case Regex.run(~r{github\.com[:/]+([\w.-]+)/([\w.-]+?)(?:\.git)?/?$}, String.trim(url)) do
      [_, owner, name] -> "#{owner}/#{name}"
      nil -> nil
    end
  end

  def github_repo(_url), do: nil

  # Codex sends the OpenTelemetry rows of a subagent thread with the thread
  # ID as the session ID (`Geared.Activity.SessionFacts`).
  defp own_session("codex"), do: %{"own_session" => true}
  defp own_session(_agent), do: %{}

  # Unix milliseconds, or Unix seconds from an older client: 10^11 seconds
  # is the year 5138, and 10^11 milliseconds is 1973. A time more than 30
  # days old or more than 5 minutes in the future is not trusted.
  defp event_time(value) do
    now = DateTime.utc_now()

    with true <- is_binary(value),
         {n, ""} <- Integer.parse(value),
         {:ok, time} <-
           DateTime.from_unix(n, if(n < 100_000_000_000, do: :second, else: :millisecond)),
         true <- DateTime.diff(now, time) in -300..(30 * 86_400) do
      DateTime.add(time, 0, :microsecond)
    else
      _ -> now
    end
  end

  # The GitHub repository of the folder where the agent runs, on every hook
  # row, so a session without a commit has its repository too
  # (`Geared.Analytics.Delivery`).
  defp repo(headers) do
    case github_repo(headers["x-geared-repo"]) do
      nil -> %{}
      repo -> %{"repo" => repo}
    end
  end

  defp device(headers) do
    id = headers["x-geared-device-id"]
    version = headers["x-geared-client-version"]
    code = headers["x-geared-last-error"]
    time = headers["x-geared-error-time"]

    if is_binary(id) and id =~ ~r/\A[0-9a-f]{32}\z/ do
      data = Map.put(queue_snapshot(headers), "device_id", id)

      data =
        if is_binary(version) and byte_size(version) <= 64 and
             version =~ ~r/\A\d+\.\d+\.\d+([-+][a-zA-Z0-9.+-]+)?\z/,
           do: Map.put(data, "client_version", version),
           else: data

      if is_binary(time) and time =~ ~r/\A\d{13}\z/ and is_binary(code) and
           code =~ ~r/\A(HTTP [45]\d\d|network|timeout|rejected|other)\z/ do
        Map.merge(data, %{"send_error" => code, "send_error_at" => String.to_integer(time)})
      else
        data
      end
    else
      %{}
    end
  end

  defp queue_snapshot(headers) do
    with pending when is_integer(pending) <- queue_number(headers["x-geared-queue-pending"]),
         failed when is_integer(failed) <- queue_number(headers["x-geared-queue-failed"]) do
      %{
        "queue_snapshot" => %{
          "pending" => pending,
          "failed" => failed,
          "age_ms" => queue_number(headers["x-geared-queue-age-ms"])
        }
      }
    else
      _ -> %{}
    end
  end

  defp queue_number(value) do
    if is_binary(value) and byte_size(value) <= 15 and value =~ ~r/\A[0-9]+\z/,
      do: String.to_integer(value)
  end

  defp person(email) when is_binary(email) and email != "", do: %{"user.email" => email}
  defp person(_email), do: %{}

  defp team(team) when is_binary(team),
    do: if(String.trim(team) == "", do: %{}, else: %{"team.name" => team})

  defp team(_team), do: %{}
end
