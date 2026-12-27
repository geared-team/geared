defmodule Geared.Analytics.SessionDrivers do
  @moduledoc """
  Which ways of working go with better outcomes, from the sessions: for
  each comparison, the sessions of the window with a practice or a skill
  against the sessions without it. The unit is a
  session, not a team week, so one team or a new install gets an answer.

  A comparison (`practice/1`, `skill/1`, `mcp/1`) is a map with `key`,
  `label`, `kind` and `flag`: a function of a session that returns true
  (with), false (without) or nil (no signal). Every comparison gets the
  same gate, the same interval and the same metrics, so a new kind, for
  example one skill, needs only its flag.

  - Sessions: the interactive main sessions of all agents with an event in
    the window, inside the filters. The signals come from
    `Geared.Analytics.Practices.signals/1`. A session without the signal of
    a practice is on neither side of that practice, so a missing signal is
    not "without".
  - Skills: one comparison for each skill that a session of the window
    ran (`Geared.Analytics.Skills.by_root/1`): the sessions that ran the
    skill against the other sessions. The signal is the same as for the
    practice "A skill": a tool call in the session.
  - MCP servers: one comparison for each MCP server that a session of the
    window used (`Geared.Analytics.Mcp.by_root/1`): the sessions that used
    the server against the sessions that have it in a list of MCP servers
    (`Geared.Analytics.Mcp.configured/1`) and did not use it. A session
    without the server in a list is on neither side, so the baseline is
    the sessions that could use the server.
  - Practices: plan mode, subagents, a skill, an MCP server (a call of a
    tool named `mcp__<server>__<tool>`) and parallel sessions, and
    three bands of the median prompt length of the session: short (under
    100 characters), medium (100 to 499) and long (500 or more). A band
    compares its sessions with the sessions of the other two bands.
  - Work type: some practices go with some tasks, for example plan mode
    with code. So the sessions without the practice count with the work
    type mix (`Geared.Analytics.Attention.work_type_sql/0`) of the sessions
    with it: a session without the practice has the weight of the sessions
    with it of its work type, divided by the sessions without it of that
    work type. A work type with sessions on one side only drops out.
  - Metrics of each side: the delivery rate (the share of the sessions
    with a delivery), the cost per delivered change (spend of the sessions
    per delivery) and the human time per delivery. A delivery is a merged pull request with the session as its
    first link, in the window
    (`Geared.Analytics.Skills.deliveries/1`).
  - Gate: values and counts always show. An effect needs
    #{30} sessions and #{10} deliveries on each side, after the work types
    without a match drop out. A gate counts sessions and deliveries, never
    people.
  - Interval: 95%, by the delta method for the two ratios and by
    Newcombe's method with Wilson intervals for the delivery rate
    (`Geared.Analytics.Stats`).

  People choose a practice for some tasks and not for others, and the work
  type catches only part of that. So a difference is a correlation, not a
  cause.
  """

  alias Geared.Rollups
  alias Geared.Analytics.{Attention, Mcp, Practices, Skills, Stats}

  @min_sessions 30
  @min_deliveries 10
  @z 1.96

  @practices [
    {:plan, "Plan mode"},
    {:subagents, "Subagents"},
    {:skill, "A skill"},
    {:mcp, "An MCP server"},
    {:parallel, "Parallel sessions"},
    {:short_prompts, "Short prompts"},
    {:medium_prompts, "Medium prompts"},
    {:long_prompts, "Long prompts"}
  ]

  # The bands of the prompt length, as indexes of
  # `Geared.Analytics.TeamWeeks.prompt_buckets/0`.
  @bands %{short_prompts: 0..2, medium_prompts: 3..3, long_prompts: 4..5}

  @metrics [:delivery_rate, :cost_per_change, :human_time_per_delivery]

  def metrics, do: @metrics
  def min_sessions, do: @min_sessions
  def min_deliveries, do: @min_deliveries

  @doc """
  The comparisons (`compare/2`) of each practice, of each skill that a
  session ran and of each MCP server that a session used (the most
  sessions first), over the sessions of the filters.
  """
  def table(filters) do
    sessions = sessions(filters)

    by_use = fn key, comparison ->
      sessions
      |> Enum.flat_map(&MapSet.to_list(Map.fetch!(&1, key)))
      |> Enum.frequencies()
      |> Enum.sort_by(fn {name, n} -> {-n, name} end)
      |> Enum.map(&comparison.(elem(&1, 0)))
    end

    rows =
      Enum.map(@practices, &practice(elem(&1, 0))) ++
        by_use.(:skills, &skill/1) ++ by_use.(:mcp, &mcp/1)

    for row <- rows, do: compare(sessions, row)
  end

  @doc "The comparison of a practice of the module doc."
  def practice(key) do
    label = Enum.find_value(@practices, fn {k, l} -> k == key && l end)
    %{key: key, label: label, kind: :practice, flag: &flag(key, &1.signals)}
  end

  @doc """
  The comparison of one skill: the sessions that ran it against the other
  sessions with the signal of the practice "A skill".
  """
  def skill(name) do
    %{
      key: "skill-" <> String.replace(name, ~r/[^\w-]/, "-"),
      label: name,
      kind: :skill,
      flag: fn s -> if Map.has_key?(s.signals, :skill), do: MapSet.member?(s.skills, name) end
    }
  end

  @doc """
  The comparison of one MCP server: the sessions that used it against the
  sessions that have it in a list and did not use it.
  """
  def mcp(server) do
    %{
      key: "mcp-" <> String.replace(server, ~r/[^\w-]/, "-"),
      label: server,
      kind: :mcp,
      flag: fn s ->
        cond do
          MapSet.member?(s.mcp, server) -> true
          MapSet.member?(s.mcp_configured, server) -> false
          true -> nil
        end
      end
    }
  end

  @doc """
  The sessions of the module doc, each with `root`, `type` (the work type),
  `cost`, `hours` (human hours), `deliveries`, `delivered` (1 with a
  delivery, else 0), `signals` (`Practices.signals/1`), `skills`
  (the names of the skills that the session ran, `Skills.by_root/1`),
  `mcp` (the MCP servers that it used, `Mcp.by_root/1`) and
  `mcp_configured` (the MCP servers of its lists, `Mcp.configured/1`).
  """
  def sessions(filters) do
    [base, signals, deliveries, skills, mcp] =
      [&base/1, &Practices.signals/1, &Skills.deliveries/1, &Skills.by_root/1, &Mcp.by_root/1]
      |> Task.async_stream(Geared.Tenant.wrap(& &1.(filters)), timeout: :infinity)
      |> Enum.map(fn {:ok, result} -> result end)

    by_session = Enum.group_by(deliveries, & &1.session_id)
    configured = base |> Enum.map(& &1.root) |> Mcp.configured()

    for r <- base do
      ds = Map.get(by_session, r.root, [])
      signals = Map.get(signals, r.root, %{})

      %{
        root: r.root,
        type: r.type,
        cost: r.cost,
        hours: Map.get(signals, :human_seconds, 0.0) / 3600,
        deliveries: length(ds),
        delivered: if(ds == [], do: 0, else: 1),
        signals: signals,
        skills: Map.get(skills, r.root, MapSet.new()),
        mcp: Map.get(mcp, r.root, MapSet.new()),
        mcp_configured: Map.get(configured, r.root, MapSet.new())
      }
    end
  end

  defp base(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT root, #{Attention.work_type_sql()} AS type, coalesce(sum(cost), 0)::float8 AS cost
      FROM rows GROUP BY root HAVING coalesce(sum(events) FILTER (WHERE interactive), 0) > 0
      """
    )
  end

  @doc """
  The sessions with the practice or skill of `row` (`practice/1`,
  `skill/1`) against the sessions without it, with the work types
  of the module doc. Returns the fields of `row` but `flag`, `known` (the
  sessions with the signal), `dropped` (the sessions of work types with
  one side only), `with` and `without` (each with `sessions`, `deliveries`
  and the `values` of each metric, nil when its base is 0), `gate` and
  `effects`.

  `gate` is `:ok` when each side has the minimum sessions and deliveries,
  else `{:sessions, n, side}` or `{:deliveries, n, side}`: the side
  (`:with` or `:without`) that needs the most, and how many more. `effects` has a difference with its `low` and `high` for each
  metric (`Geared.Analytics.Stats`) only when the gate is `:ok`, and is
  empty otherwise.
  """
  def compare(sessions, row) do
    flagged = for s <- sessions, f <- [row.flag.(s)], f != nil, do: {f, s}

    by_type = fn side ->
      for {^side, s} <- flagged, reduce: %{} do
        acc -> Map.update(acc, s.type, [s], &[s | &1])
      end
    end

    {yes, no} = {by_type.(true), by_type.(false)}
    count = fn by -> by |> Map.values() |> Enum.sum_by(&length/1) end
    treated = for {type, ss} <- yes, Map.has_key?(no, type), s <- ss, do: {s, 1.0}

    control =
      for {type, ss} <- no,
          Map.has_key?(yes, type),
          w = length(yes[type]) / length(ss),
          s <- ss,
          do: {s, w}

    sides = %{with: side(treated), without: side(control)}
    gate = gate(sides, %{with: count.(yes), without: count.(no)})

    row
    |> Map.delete(:flag)
    |> Map.merge(sides)
    |> Map.merge(%{
      known: length(flagged),
      dropped: length(flagged) - length(treated) - length(control),
      gate: gate,
      effects: if(gate == :ok, do: effects(treated, control), else: %{})
    })
  end

  defp flag(practice, signals) when is_map_key(@bands, practice) do
    if i = signals[:prompt_length], do: i in @bands[practice]
  end

  defp flag(practice, signals), do: signals[practice]

  defp side(group) do
    value = fn num, den -> with {r, _} <- Stats.ratio(group, num, den), do: r end

    %{
      sessions: length(group),
      deliveries: Enum.sum_by(group, fn {s, _} -> s.deliveries end),
      values: %{
        delivery_rate: value.(& &1.delivered, fn _ -> 1 end),
        cost_per_change: value.(& &1.cost, & &1.deliveries),
        human_time_per_delivery: value.(& &1.hours, & &1.deliveries)
      }
    }
  end

  # When both sides need as many, the side with fewer sessions before the
  # match names the need: with no session with a practice, both sides are
  # empty, and the sessions with it are missing.
  defp gate(sides, signal) do
    need = fn key, min ->
      {n, _, side} =
        Enum.max(for {side, s} <- sides, do: {min - Map.fetch!(s, key), -signal[side], side})

      {n, side}
    end

    case {need.(:sessions, @min_sessions), need.(:deliveries, @min_deliveries)} do
      {{n, side}, _} when n > 0 -> {:sessions, n, side}
      {_, {n, side}} when n > 0 -> {:deliveries, n, side}
      _ -> :ok
    end
  end

  defp effects(t, c) do
    %{
      delivery_rate: Stats.rate_difference(t, c, & &1.delivered, fn _ -> 1 end, @z),
      cost_per_change: Stats.relative(t, c, & &1.cost, & &1.deliveries, @z),
      human_time_per_delivery: Stats.relative(t, c, & &1.hours, & &1.deliveries, @z)
    }
  end
end
