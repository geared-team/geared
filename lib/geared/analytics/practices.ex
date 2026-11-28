defmodule Geared.Analytics.Practices do
  @moduledoc """
  The practices of a person next to the median of their team, for the
  coaching summary of the person page. No rank: the result has the share
  of the person, the team median and the count of people, never the shares
  of other people.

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
  The practices of `person` in `team`, next to the team median. `filters`
  are the access filters of the page: the person filter goes away and the
  teams stay, so a member reads only the teams that they may see.

  Returns `%{sessions, people, rows}`: the base sessions of the person,
  the people of the team with a base session, and one row for each
  practice with `key`, `label`, `share` (nil when not collected), `known`
  (the base sessions of the person with the signal), `median` (nil
  without a share in the team) and `people` (the people with a share).
  """
  def compare(filters, person, team) do
    filters = %{filters | person: nil, teams: if(team, do: [team], else: filters.teams)}
    key = {String.downcase(person), team}

    people =
      filters
      |> sessions()
      |> Enum.filter(fn {{_person, t}, _} -> t == team end)
      |> Map.new()

    own = Map.get(people, key, %{base: MapSet.new()})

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

  # For each `{person, team}`: `base`, the set of base sessions, and for
  # each practice `{known, flagged}`, the sets of sessions with the signal
  # and with the practice.
  defp sessions(filters) do
    base =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT DISTINCT lower(person) AS person, team, root FROM rows
        WHERE events > 0 AND interactive AND person IS NOT NULL
        """
      )

    signals = signals(filters)

    base
    |> Enum.group_by(&{&1.person, &1.team}, & &1.root)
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
      |> Task.async_stream(& &1.(filters), timeout: :infinity)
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
        percentile_disc(0.5) WITHIN GROUP (ORDER BY array_position($9::text[], own_length))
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

  # The engaged spans cut at the window, for each person (`who`, or the
  # session without a person). `n` is the count of spans that run from a
  # point `t` of the person to the next point. `share` and `overlap` sum
  # the pieces before `t`: the seconds divided by `n`, and the seconds
  # with `n` above 1. A span runs from one point to another, so its part
  # of a sum is the difference of the sums at its end and at its start.
  # The joins match equal points, and no span meets each other span.
  defp span_signals(filters) do
    Rollups.all(
      "session_spans",
      filters,
      """
      , w AS (
        SELECT root, person IS NOT NULL AS named, coalesce(lower(person), 'session:' || root) AS who,
          greatest(started_at, $1) AS s, least(ended_at, $2) AS f
        FROM rows WHERE ended_at > $1 AND started_at < $2
      ),
      e AS (
        SELECT who, t, sum(d) AS d
        FROM (SELECT who, s AS t, 1 AS d FROM w UNION ALL SELECT who, f, -1 FROM w) x
        GROUP BY who, t
      ),
      n AS (
        SELECT who, t, lead(t) OVER o AS next, sum(d) OVER o AS n
        FROM e WINDOW o AS (PARTITION BY who ORDER BY t)
      ),
      c AS (
        SELECT who, t,
          coalesce(sum(extract(epoch FROM next - t) / n) FILTER (WHERE n > 0) OVER b, 0) AS share,
          coalesce(sum(extract(epoch FROM next - t)) FILTER (WHERE n > 1) OVER b, 0) AS overlap
        FROM n WINDOW b AS (PARTITION BY who ORDER BY t ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING)
      )
      SELECT w.root, sum(cf.share - cs.share) AS seconds,
        CASE WHEN bool_or(w.named) THEN bool_or(cf.overlap > cs.overlap) END AS parallel
      FROM w
      JOIN c cs ON cs.who = w.who AND cs.t = w.s
      JOIN c cf ON cf.who = w.who AND cf.t = w.f
      GROUP BY w.root
      """
    )
  end
end
