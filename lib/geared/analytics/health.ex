defmodule Geared.Analytics.Health do
  @moduledoc """
  Which signals each person sends, for the health page. A signal is
  present, missing or unknown for a person in a window, never zero:

  - `present`: the signal arrived in the window.
  - `missing`: the person had a chance to send it in the window, with an
    agent that can send it, and it did not arrive.
  - `unknown`: Geared cannot tell. No agent of the person can send the
    signal, or nothing in the window gave a chance to send it.

  The signals, the rows that carry them, and the chance to send them:

  - OpenTelemetry: an event or a metric point with source `otel`. Every
    row of a session is a chance. OpenCode has no OpenTelemetry.
  - Hook: an event with source `hook` (`Geared.Ingest.Hook`). Every row of
    a session is a chance.
  - Tool details: a shell `tool_result` with a command, or a `Skill`
    `tool_result` with a skill name. Claude Code sends them only with
    `OTEL_LOG_TOOL_DETAILS=1`. The chance is such a tool call.
  - Skill list: a `session_skills` row. An empty list is present. The
    chance is a session start in the window: a session whose first row is
    in the window, or a `session_config` row, because an older client
    sends the configuration without the list.
  - Configuration: a `session_config` row from the SessionStart hook. The
    chance is a session whose first row is in the window.
  - MCP and plugin list: a `session_config` row with `mcp_servers`, which
    the client sends from Claude Code with the plugins and the rule counts
    (`Geared.Ingest.Hook.toolset/1`). An empty list is present. The chance
    is the same as for the skill list. Only Claude Code sends it.
  - Prompt features: a hook `turn_start` with `own_length`, which the
    client computes (`Geared.Analytics.TurnClasses`). The chance is a
    prompt: an OpenTelemetry `prompt` or a hook `turn_start`.
  - Permission mode: a hook `turn_start` with `permission_mode`. The
    chance is a prompt from Claude Code or Codex.
  - Client version: `service.version` of an OpenTelemetry request or
    metric point. It comes with OpenTelemetry, so it is present or
    unknown, never missing. Rows from before Geared stored it are unknown.

  A row is a person: the person of each session, as in `Geared.Rollups`
  (the OpenTelemetry person, else the hook person). Sessions without a
  person give one row for each agent. The people on the team roster
  (`team_members`) of the filters get a row also without data, so the
  page shows who sends nothing: their OpenTelemetry and hook are missing.
  A viewer with a person filter gets their own row.

  The page reads at most the last 30 days of the selected range. It uses
  hourly summaries for complete hours and raw rows for partial hours and
  sessions without usable summaries. It shows only states, versions and times.
  """

  @max_days 30

  import Ecto.Query
  alias Geared.Accounts.Team
  alias Geared.Repo
  alias Geared.Rollups
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.Query

  @signals [
    {:otel, "OpenTelemetry", "claude-settings",
     "Turn on OpenTelemetry in the agent settings. Cursor sends it only on the Enterprise plan."},
    {:hook, "Hook", "claude-hooks", "Install the Geared client and add the hooks."},
    {:tool_details, "Tool details", "claude-settings",
     "Set OTEL_LOG_TOOL_DETAILS=1 in the Claude Code settings."},
    {:skills, "Skill list", "client",
     "Add the SessionStart hook and install the latest Geared client. Older clients send no skill list."},
    {:config, "Configuration", "claude-hooks", "Add the SessionStart hook."},
    {:toolset, "MCP and plugin list", "client",
     "Add the SessionStart hook and install the latest Geared client. Older clients send no MCP server or plugin list."},
    {:prompt_features, "Prompt features", "client",
     "Add the UserPromptSubmit hook and install the latest Geared client."},
    {:permission_mode, "Permission mode", "claude-hooks",
     "Add the UserPromptSubmit hook. Claude Code and Codex send the permission mode with each prompt."},
    {:version, "Client version", "claude-settings",
     "The version comes with OpenTelemetry. Turn on OpenTelemetry to get it."}
  ]

  # The agents that can send each signal. nil is an agent that Geared does
  # not know, such as a person on the roster without data: every agent
  # sends OpenTelemetry or the hook.
  @agents %{
    otel: [nil, "claude_code", "codex", "gemini_cli", "cursor"],
    hook: [nil, "claude_code", "codex", "gemini_cli", "cursor", "opencode"],
    tool_details: ~w(claude_code codex),
    skills: ~w(claude_code codex gemini_cli cursor),
    config: ~w(claude_code codex gemini_cli cursor),
    toolset: ~w(claude_code),
    prompt_features: ~w(claude_code codex gemini_cli cursor opencode),
    permission_mode: ~w(claude_code codex),
    # The version comes with OpenTelemetry, so no agent misses it alone.
    version: []
  }

  def supports?(agent, signal), do: agent in @agents[signal]

  @doc "The signals as `{key, label, setup section id, fix}`, in the order of the page."
  def signals, do: @signals

  @doc """
  The id of the setup section that sets up `signal` for `agent`. The
  client sends the skill list, the MCP and plugin list and the prompt
  features for every agent that has them.
  """
  def section(signal, _agent) when signal in [:skills, :toolset, :prompt_features],
    do: "client"

  def section(signal, agent) when signal in [:otel, :tool_details, :version],
    do:
      Map.get(
        %{"codex" => "codex-config", "gemini_cli" => "gemini", "cursor" => "cursor"},
        agent,
        "claude-settings"
      )

  def section(_signal, agent),
    do:
      Map.get(
        %{
          "codex" => "codex-hooks",
          "gemini_cli" => "gemini",
          "cursor" => "cursor",
          "opencode" => "opencode"
        },
        agent,
        "claude-hooks"
      )

  @doc """
  One row for each person in the filters, with the people with a missing
  signal first. Each row has `person` (nil for the sessions without a
  person), `agents`, `teams`, `versions` (the newest version of each
  agent), `last_seen` and `signals`: a map from each signal key to
  `%{state: :present | :missing | :unknown, at: time or nil, missing:
  agents, agents: %{agent => state}}`, where `missing` lists the agents
  that miss the signal and `agents` has the state of each agent.
  """
  def rows(filters), do: rows(filters, nil)

  defp rows(filters, kinds) do
    filters = window(filters)
    sessions = sessions(filters, kinds)

    people =
      sessions
      |> Enum.group_by(
        &if(&1.person, do: {:person, String.downcase(&1.person)}, else: {:agent, &1.agent})
      )
      |> Map.merge(Map.new(roster(filters), &{{:person, &1}, []}), fn _key, s, _ -> s end)

    people
    |> Enum.map(fn {key, sessions} -> row(key, sessions) end)
    |> Enum.sort_by(&{not gaps?(&1), is_nil(&1.person), &1.person || &1.agents})
  end

  defp row({kind, id}, sessions) do
    # A person without sessions is a session of an unknown agent with no rows.
    counted = if sessions == [], do: [%{agent: nil}], else: sessions

    %{
      person: if(kind == :person, do: id),
      agents:
        sessions |> Enum.map(& &1.agent) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.sort(),
      teams:
        sessions |> Enum.map(& &1.team) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.sort(),
      channels:
        sessions
        |> Enum.group_by(& &1.agent)
        |> Enum.map(fn {agent, group} ->
          otel = latest(Enum.map(group, & &1.otel_at))
          hook = latest(Enum.map(group, & &1.hook_at))
          {agent, [otel: otel, hook: hook]}
        end)
        |> Enum.sort(),
      versions: versions(sessions),
      last_seen: latest(Enum.flat_map(sessions, &[&1.otel_at, &1.hook_at])),
      signals: Map.new(@signals, fn {key, _, _, _} -> {key, signal(key, counted)} end)
    }
  end

  @doc """
  Channels with no event in the window or no event for at least a week
  before the requested end. The reporting window can end at the last event.
  """
  def quiet_channels(rows, until) do
    cutoff = DateTime.add(until, -7, :day)

    for row <- rows,
        {agent, channels} <- row.channels,
        {signal, at} <- channels,
        supports?(agent, signal),
        is_nil(at) or DateTime.compare(at, cutoff) != :gt do
      %{person: row.person, agent: agent, signal: signal, at: at}
    end
  end

  defp gaps?(row), do: Enum.any?(row.signals, fn {_, s} -> s.state == :missing end)

  # The newest version of each agent: the version of its session with the
  # last OpenTelemetry row.
  defp versions(sessions) do
    sessions
    |> Enum.filter(& &1.version)
    |> Enum.group_by(& &1.agent)
    |> Enum.map(fn {agent, s} -> {agent, Enum.max_by(s, & &1.otel_at, DateTime).version} end)
    |> Enum.sort()
  end

  # The state of a signal for a person, from the state of each agent of the
  # person. An agent is present when one of its sessions has the signal,
  # else missing when one of its sessions had a chance, else unknown. The
  # person misses the signal when one agent misses it, so another agent
  # does not hide the gap. `missing` names those agents.
  defp signal(key, sessions) do
    agents =
      sessions
      |> Enum.group_by(& &1.agent)
      |> Enum.map(fn {agent, s} -> {agent, fold(Enum.map(s, &session_state(key, &1)))} end)

    missing = for {agent, :missing} <- agents, do: agent
    state = if missing == [], do: fold(Enum.map(agents, &elem(&1, 1))), else: :missing

    %{
      state: state,
      at: latest(Enum.map(sessions, &arrived(key, &1))),
      missing: Enum.sort(missing),
      agents: Map.new(agents)
    }
  end

  defp fold(states) do
    cond do
      :present in states -> :present
      :missing in states -> :missing
      true -> :unknown
    end
  end

  defp session_state(key, s) do
    cond do
      arrived(key, s) -> :present
      supports?(s.agent, key) and chance?(key, s) -> :missing
      true -> :unknown
    end
  end

  defp arrived(:version, s), do: s[:version] && s.otel_at
  defp arrived(key, s), do: s[at(key)]

  defp at(:otel), do: :otel_at
  defp at(:hook), do: :hook_at
  defp at(:tool_details), do: :details_at
  defp at(:skills), do: :skills_at
  defp at(:config), do: :config_at
  defp at(:toolset), do: :toolset_at
  defp at(:prompt_features), do: :features_at
  defp at(:permission_mode), do: :mode_at

  # Every row of a session is a chance to send OpenTelemetry and the hook.
  # A person without sessions had the chance too.
  defp chance?(key, _s) when key in [:otel, :hook], do: true
  defp chance?(:tool_details, s), do: s.detail_calls
  defp chance?(key, s) when key in [:skills, :toolset], do: s.started or s.config_at != nil
  defp chance?(:config, s), do: s.started
  defp chance?(key, s) when key in [:prompt_features, :permission_mode], do: s.prompts

  defp latest(times) do
    case Enum.reject(times, &is_nil/1) do
      [] -> nil
      times -> Enum.max(times, DateTime)
    end
  end

  @doc """
  For each signal, the people who send it and the people for whom it
  applies (present or missing), as `%{key => {present, applicable}}`.
  Rows without a person do not count.
  """
  def summary(rows) do
    people = Enum.filter(rows, & &1.person)

    Map.new(@signals, fn {key, _, _, _} ->
      states = Enum.map(people, & &1.signals[key].state)
      present = Enum.count(states, &(&1 == :present))
      {key, {present, present + Enum.count(states, &(&1 == :missing))}}
    end)
  end

  @doc """
  For each signal, the people who send it with each agent, as `%{key =>
  [{agent, present, applicable}]}`, where `applicable` counts the people
  for whom the agent can send it (present or missing). A person who uses
  two agents counts for each. An agent for whom the signal applies to
  nobody is not in the list. Rows without a person and people without
  data do not count. The person total of `summary/1` counts a person as
  present only when every agent of the person sends the signal, so this
  list names the agent behind a gap, such as Codex without a skill list.
  """
  def by_agent(rows) do
    states =
      for r <- rows,
          r.person,
          {key, signal} <- r.signals,
          {agent, st} <- signal.agents,
          agent,
          st != :unknown,
          do: {key, agent, st}

    Map.new(@signals, fn {key, _, _, _} ->
      counts =
        for {^key, agent, st} <- states, reduce: %{} do
          acc -> Map.update(acc, agent, count(st), &add(&1, count(st)))
        end

      {key, counts |> Enum.map(fn {agent, {p, a}} -> {agent, p, a} end) |> Enum.sort()}
    end)
  end

  defp count(:present), do: {1, 1}
  defp count(:missing), do: {0, 1}
  defp add({p, a}, {q, b}), do: {p + q, a + b}

  # The event kinds that carry a signal and its chance. A session without a
  # row of these kinds is unknown for the signal, so the gap of the signal
  # reads only these rows. The other signals need every row of a session:
  # their chance is any row or a session start.
  @kinds %{
    tool_details: ~w(tool_result),
    prompt_features: ~w(prompt turn_start),
    permission_mode: ~w(prompt turn_start)
  }

  @doc """
  The people who miss `signal` in the filters and the people for whom it
  applies, as `{missing, applicable}`, for the cards that are empty
  without it.
  """
  def gap(filters, signal) do
    {present, applicable} = filters |> rows(@kinds[signal]) |> summary() |> Map.fetch!(signal)
    {applicable - present, applicable}
  end

  @doc """
  The people who send `signal` with each agent in the filters, as in
  `by_agent/1`, from the rows that the signal needs.
  """
  def coverage(filters, signal),
    do: filters |> rows(@kinds[signal]) |> by_agent() |> Map.fetch!(signal)

  # The filters with at most the last @max_days days of their window.
  defp window(%{since: since, until: until} = filters),
    do: %{filters | since: Enum.max([since, DateTime.add(until, -@max_days * 86_400)], DateTime)}

  @detail_tools elem(Geared.Analytics.Attention.categories(), 1)

  @columns "session_id, hour, agent, otel_at, hook_at, detail_calls, details_at, prompts, features_at, mode_at, config_at, toolset_at, version, skills_at"

  @doc """
  Rebuild the hours from the UTC hour `since` for the given sessions.
  The rollup worker calls this function inside its refresh transaction.
  """
  def refresh(ids, since, until \\ nil) do
    hours = from h in "session_hour_health", where: h.session_id in ^ids and h.hour >= ^since
    hours = if until, do: where(hours, [h], h.hour < ^until), else: hours
    Repo.delete_all(hours, timeout: :infinity)

    Repo.query!(
      """
      INSERT INTO session_hour_health (#{@columns})
      #{hours("session_id = ANY($1) AND time >= $2 AND time < coalesce($3::timestamp, 'infinity')", nil)}
      """,
      [ids, since, until],
      timeout: :infinity
    )

    :ok
  end

  # Keep the agent of each raw row for the agent filter. Session facts
  # supply the display agent and the current access rules at read time.
  # Skill lists belong to the session. Keep them separate so the agent
  # filter can select activity in one hour and a list in another.
  defp hours(filter, kinds) do
    tools = Enum.map_join(@detail_tools, ", ", &"'#{&1}'")

    """
    WITH r AS (
      SELECT session_id, agent, time, source = 'otel' AS otel, source = 'hook' AS hook,
        kind = 'tool_result' AND data->>'tool' IN (#{tools}, 'Skill') AS detail_call,
        kind = 'tool_result' AND ((data->>'tool' IN (#{tools}) AND data ? 'command')
          OR (data->>'tool' = 'Skill' AND data ? 'skill')) AS detail,
        kind IN ('prompt', 'turn_start') AS prompt,
        kind = 'turn_start' AND data ? 'own_length' AS features,
        kind = 'turn_start' AND data ? 'permission_mode' AS mode,
        kind = 'session_config' AS config,
        kind = 'session_config' AND data ? 'mcp_servers' AS toolset,
        CASE WHEN kind = 'request' AND source = 'otel' THEN attributes->>'service.version' END AS version
      FROM events
      WHERE session_id IS NOT NULL AND (#{filter}) #{kinds_sql(kinds)}
      #{metric_points_sql(filter, kinds)}
    )
    SELECT session_id, date_trunc('hour', time) AS hour, agent,
      max(time) FILTER (WHERE otel) AS otel_at, max(time) FILTER (WHERE hook) AS hook_at,
      bool_or(detail_call) AS detail_calls, max(time) FILTER (WHERE detail) AS details_at,
      bool_or(prompt) AS prompts, max(time) FILTER (WHERE features) AS features_at,
      max(time) FILTER (WHERE mode) AS mode_at, max(time) FILTER (WHERE config) AS config_at,
      max(time) FILTER (WHERE toolset) AS toolset_at,
      max(version) AS version, NULL::timestamp AS skills_at
    FROM r GROUP BY session_id, hour, agent
    UNION ALL
    SELECT session_id, date_trunc('hour', time) AS hour, NULL, NULL, NULL, NULL, NULL,
      NULL, NULL, NULL, NULL, NULL, NULL, max(time)
    FROM session_skills WHERE #{filter}
    GROUP BY session_id, hour
    """
  end

  defp sessions(filters, kinds) do
    {h1, h2} = Rollups.split(filters)
    pending = "session_id = ANY(ARRAY(SELECT session_id FROM pending))"

    """
    WITH pending AS (#{Rollups.unbuilt_sessions()}),
    hours AS (
      SELECT #{@columns} FROM session_hour_health
      WHERE hour >= $3 AND hour < $4 AND session_id NOT IN (SELECT session_id FROM pending)
      UNION ALL
      (#{hours("(time >= $1 AND time < $3) OR (time >= $4 AND time < $2)", kinds)})
      UNION ALL
      (#{hours("#{pending} AND time >= $3 AND time < $4", kinds)})
    ),
    e AS (
      SELECT session_id, max(otel_at) AS otel_at, max(hook_at) AS hook_at,
        bool_or(detail_calls) AS detail_calls, max(details_at) AS details_at,
        bool_or(prompts) AS prompts, max(features_at) AS features_at,
        max(mode_at) AS mode_at, max(config_at) AS config_at, max(toolset_at) AS toolset_at,
        max(version) AS version, max(skills_at) AS skills_at
      FROM hours WHERE $5::text IS NULL OR agent = $5 OR skills_at IS NOT NULL
      GROUP BY session_id
      HAVING bool_or(skills_at IS NULL)
    ),
    f AS (#{SessionFacts.merged_sql("SELECT session_id FROM e")}),
    x AS (
      SELECT e.*, f.agent, #{Query.team_name_sql("coalesce(f.otel_team, f.team)")} AS team,
        lower(coalesce(f.otel_team, f.team)) AS team_key,
        coalesce(f.otel_person, f.person) AS person, coalesce(f.first_at >= $1, false) AS started
      FROM e LEFT JOIN f ON f.session_id = e.session_id
        #{Query.team_name_join("coalesce(f.otel_team, f.team)", 8)}
    )
    SELECT agent, team, person, started, otel_at, hook_at, detail_calls, details_at, prompts,
      features_at, mode_at, config_at, toolset_at, skills_at, version
    FROM x
    WHERE ($6::text[] IS NULL OR team_key = ANY($6)) AND ($7::text IS NULL OR person = $7)
    """
    |> Repo.query!(
      [
        filters.since,
        filters.until,
        h1,
        h2,
        filters[:agent],
        Query.team_keys(filters),
        filters[:person]
      ] ++
        Query.team_name_params(filters)
    )
    |> then(fn %{columns: columns, rows: rows} ->
      keys = Enum.map(columns, &String.to_existing_atom/1)
      Enum.map(rows, fn row -> keys |> Enum.zip(Enum.map(row, &utc/1)) |> Map.new() end)
    end)
  end

  # The metric points carry only OpenTelemetry and the version.
  defp metric_points_sql(filter, nil) do
    """
    UNION ALL
    SELECT session_id, agent, time, true, false, false, false, false, false, false, false, false,
      attributes->>'service.version'
    FROM metric_points
    WHERE session_id IS NOT NULL AND source = 'otel' AND (#{filter})
    """
  end

  defp metric_points_sql(_filter, _kinds), do: ""

  defp kinds_sql(nil), do: ""
  defp kinds_sql(kinds), do: "AND kind IN (#{Enum.map_join(kinds, ", ", &"'#{&1}'")})"

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(value), do: value

  # The emails on the roster of the teams in the filters, in lower case,
  # and the person of a person filter.
  defp roster(filters) do
    teams = Query.team_keys(filters)
    person = filters[:person] && String.downcase(filters.person)

    roster =
      from t in Team,
        join: u in assoc(t, :users),
        distinct: true,
        select: fragment("lower(?)", u.email)

    roster =
      if teams, do: where(roster, [t], fragment("lower(?)", t.name) in ^teams), else: roster

    roster =
      if person, do: where(roster, [_, u], fragment("lower(?)", u.email) == ^person), else: roster

    emails = Repo.all(roster)

    if person, do: Enum.uniq([person | emails]), else: emails
  end
end
