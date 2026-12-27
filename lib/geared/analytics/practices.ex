defmodule Geared.Analytics.Practices do
  @moduledoc """
  The practices of a person next to the median of their team, or of
  everyone when the org does not use teams, for the coaching summary of
  the person page. No rank: the result has the share of the person, the
  median and the count of people, never the shares of other people.

  The base is the interactive main sessions of the window
  (`session_hours`, a subagent thread is part of its main session). A
  share is the sessions with the practice, of the base sessions that carry
  the signal:

  - `plan`: a human turn in plan mode, or a plan answered by hand. The
    signal is a turn with a known permission mode, which needs the Geared
    hook (`session_turns`).
  - `subagents`: a subagent thread (`session_hour_models`). The signal is
    a model request in the session.
  - `skill`: a call of the Skill tool or a skill run (`session_hour_tools`).
    The signal is a tool call in the session.
  - `mcp`: a tool named `mcp__<server>__<tool>` (`session_hour_tools`). The
    signal is a tool call in the session.
  - `parallel`: an engaged span of the session (`session_spans`) overlaps
    an engaged span of another main session of the same person. The signal
    is an engaged span in the session.

  A person without the signal in any base session has no share: the signal
  is not collected for them, and the page says so. The team median is over
  the people of the team with a share, the person included. A person
  counts with their sessions of the team only.
  """

  alias Geared.Rollups
  alias Geared.Analytics.{TeamWeeks, Timing}

  @practices [
    {:plan, "Plan mode"},
    {:subagents, "Subagents"},
    {:skill, "A skill"},
    {:parallel, "Parallel sessions"},
    {:mcp, "An MCP server"}
  ]

  def all, do: Enum.map(@practices, fn {key, label} -> {Atom.to_string(key), label} end)

  @doc """
  The practices of `person` in `team`, next to the median of the team.
  With a nil team, the median is over everyone in the teams of `filters`:
  the whole org without a team filter. `filters` are the access filters of
  the page, and the person filter goes away.

  Returns `%{sessions, people, rows}`: the base sessions of the person,
  the people of the group with a base session, and one row for each
  practice with `key`, `label`, `share` (nil when not collected), `known`
  (the base sessions of the person with the signal), `median` (nil
  without a share in the team) and `people` (the people with a share).
  """
  def compare(filters, person, team) do
    filters = %{filters | person: nil, teams: if(team, do: [team], else: filters.teams)}
    people = sessions(filters)
    own = Map.get(people, String.downcase(person), %{base: MapSet.new()})

    %{
      sessions: MapSet.size(own.base),
      people: map_size(people),
      rows:
        for {practice, label} <- all() do
          shares = for {_, p} <- people, s = share(p, practice), s != nil, do: s
          {share, known} = share_known(own, practice)

          %{
            key: practice,
            label: label,
            share: share,
            known: known,
            median: median(shares),
            people: length(shares)
          }
        end
    }
  end

  @doc """
  The practices of each person in the filters, by lower case email, as a
  list of `{key, share}` in the order of `all/0`, with the share of
  `compare/3` (nil when not collected). A person without a base session
  has no entry.
  """
  def by_person(filters) do
    for {person, p} <- sessions(filters), into: %{} do
      {person, for({practice, _label} <- all(), do: {practice, share(p, practice)})}
    end
  end

  defp share(p, practice), do: p |> share_known(practice) |> elem(0)

  defp share_known(%{base: base} = p, practice) do
    {known, flagged} = Map.get(p, practice, {MapSet.new(), MapSet.new()})
    known = MapSet.intersection(known, base)
    n = MapSet.size(known)
    flagged = flagged |> MapSet.intersection(known) |> MapSet.size()
    {if(n > 0, do: flagged / n), n}
  end

  @doc "The median of a list of numbers, nil for an empty list."
  def median([]), do: nil

  def median(values) do
    sorted = Enum.sort(values)
    n = length(sorted)
    mid = div(n, 2)

    if rem(n, 2) == 1,
      do: Enum.at(sorted, mid),
      else: (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
  end

  # For each person: `base`, the set of base sessions, and for
  # each practice `{known, flagged}`, the sets of sessions with the signal
  # and with the practice.
  defp sessions(filters) do
    base =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT DISTINCT lower(person) AS person, root FROM rows
        WHERE events > 0 AND interactive AND person IS NOT NULL
        """
      )

    signals = signals(filters)

    base
    |> Enum.group_by(& &1.person, & &1.root)
    |> Map.new(fn {key, roots} ->
      practices =
        Map.new(@practices, fn {name, _} ->
          known = for root <- roots, Map.has_key?(signals[root] || %{}, name), do: root
          flagged = for root <- known, signals[root][name], do: root
          {Atom.to_string(name), {MapSet.new(known), MapSet.new(flagged)}}
        end)

      {key, Map.put(practices, :base, MapSet.new(roots))}
    end)
  end

  @doc """
  The signals of each session in the filters, as a map from the main
  session (`root`) to a map with a key for each signal that the session
  carries. A key is missing when the session does not carry the signal.

  - `plan`, `subagents`, `skill`, `mcp` and `parallel`: whether the
    session has the practice, with the rules of the module doc. Only a
    session with a person has `parallel`.
  - `prompt_length`: the median own length of the prompts of the
    interactive turns, as the index of `TeamWeeks.prompt_buckets/0`, as
    `TeamWeeks` does for a team week.
  - `human_seconds`: the human time of the session in the window. While
    `n` sessions of one person run at the same time, each one gets `1/n`
    of the time. So the seconds of the sessions of a person add up to the
    human time of the person (`Geared.Analytics.Timing`). A session
    without a person counts alone.
  """
  def signals(filters) do
    [turns, models, tools, spans] =
      [&turn_signals/1, &model_signals/1, &tool_signals/1, &span_signals/1]
      |> Task.async_stream(Geared.Tenant.wrap(& &1.(filters)), timeout: :infinity)
      |> Enum.map(fn {:ok, rows} -> rows end)

    sessions = fn rows, fun ->
      Map.new(rows, fn r ->
        {r.root, r |> fun.() |> Enum.reject(&is_nil(elem(&1, 1))) |> Map.new()}
      end)
    end

    [
      sessions.(turns, &[plan: if(&1.known, do: &1.plan), prompt_length: &1.prompt_length]),
      sessions.(models, &[subagents: &1.subagents]),
      sessions.(tools, &[skill: &1.skill, mcp: &1.mcp]),
      sessions.(spans, &[parallel: &1.parallel, human_seconds: Timing.float(&1.seconds)])
    ]
    |> Enum.reduce(%{}, &Map.merge(&2, &1, fn _root, a, b -> Map.merge(a, b) end))
  end

  defp turn_signals(filters) do
    Rollups.all(
      "session_turns",
      filters,
      """
      SELECT root,
        bool_or(permission_mode IS NOT NULL OR plan_approvals + plan_rejections > 0) AS known,
        bool_or(permission_mode = 'plan' OR plan_approvals + plan_rejections > 0) AS plan,
        percentile_disc(0.5) WITHIN GROUP (ORDER BY array_position($9::text[], own_length) - 1)
          AS prompt_length
      FROM rows WHERE interactive AND started_at >= $1 AND started_at < $2
      GROUP BY root
      """,
      [TeamWeeks.prompt_buckets()]
    )
  end

  defp model_signals(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      "SELECT root, bool_or(thread = 'subagent') AS subagents FROM rows GROUP BY root"
    )
  end

  defp tool_signals(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT root, bool_or(tool = 'Skill') AS skill, bool_or(starts_with(tool, 'mcp__')) AS mcp
      FROM rows GROUP BY root
      """
    )
  end

  # The engaged spans cut at the window, for each person (`who`, a hash of
  # the person, or of the session without one). Each span gives a point at
  # its start (+1) and at its end (-1). In the order of the points, `n` is
  # the count of the spans that run from a point to the next one, and an
  # end comes before a start at the same time, so two spans that only
  # touch do not overlap. `share` and `overlap` sum the pieces before a
  # point: the seconds divided by `n`, and the seconds with `n` above 1.
  # The part of a span is the sum at its end minus the sum at its start,
  # so one sort gives all spans, with no join of a span to the others.
  defp span_signals(filters) do
    Rollups.all(
      "session_spans",
      filters,
      """
      , w AS (
        SELECT root, person IS NOT NULL AS named,
          hashtextextended(coalesce(lower(person), 'session:' || root), 0) AS who,
          greatest(started_at, $1) AS s, least(ended_at, $2) AS f
        FROM rows WHERE ended_at > $1 AND started_at < $2
      ),
      e AS (SELECT root, named, who, s AS t, 1 AS d FROM w UNION ALL SELECT root, named, who, f, -1 FROM w),
      n AS (
        SELECT root, named, who, t, d, sum(d) OVER o AS n,
          extract(epoch FROM lead(t) OVER o - t)::float8 AS seconds
        FROM e WINDOW o AS (PARTITION BY who ORDER BY t, d, root ROWS UNBOUNDED PRECEDING)
      ),
      c AS (
        SELECT root, named, d,
          coalesce(sum(seconds / n) FILTER (WHERE n > 0) OVER b, 0) AS share,
          coalesce(sum(seconds) FILTER (WHERE n > 1) OVER b, 0) AS overlap
        FROM n WINDOW b AS (
          PARTITION BY who ORDER BY t, d, root ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        )
      )
      SELECT root, sum(-d * share) AS seconds,
        CASE WHEN bool_or(named) THEN sum(-d * overlap) > 0 END AS parallel
      FROM c GROUP BY root
      """
    )
  end
end
