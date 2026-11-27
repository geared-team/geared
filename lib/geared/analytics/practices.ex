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

  @practices [
    {"plan", "Plan mode"},
    {"subagents", "Subagents"},
    {"skill", "A skill"},
    {"parallel", "Parallel sessions"},
    {"mcp", "An MCP server"}
  ]

  def all, do: @practices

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
        for {practice, label} <- @practices do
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

    turns =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT lower(person) AS person, team, root,
          bool_or(permission_mode IS NOT NULL OR plan_approvals + plan_rejections > 0) AS known,
          bool_or(permission_mode = 'plan' OR plan_approvals + plan_rejections > 0) AS plan
        FROM rows WHERE interactive AND person IS NOT NULL AND started_at >= $1 AND started_at < $2
        GROUP BY 1, 2, 3
        """
      )

    models =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        SELECT lower(person) AS person, team, root, true AS known,
          bool_or(thread = 'subagent') AS subagents
        FROM rows WHERE person IS NOT NULL GROUP BY 1, 2, 3
        """
      )

    tools =
      Rollups.all(
        "session_hour_tools",
        filters,
        """
        SELECT lower(person) AS person, team, root, true AS known,
          bool_or(tool = 'Skill') AS skill, bool_or(starts_with(tool, 'mcp__')) AS mcp
        FROM rows WHERE person IS NOT NULL GROUP BY 1, 2, 3
        """
      )

    spans =
      Rollups.all(
        "session_spans",
        filters,
        """
        , w AS (
          SELECT lower(person) AS person, team, root, started_at, ended_at FROM rows
          WHERE person IS NOT NULL AND ended_at > $1 AND started_at < $2
        )
        SELECT a.person, a.team, a.root, true AS known, bool_or(b.root IS NOT NULL) AS parallel
        FROM w a LEFT JOIN w b ON b.person = a.person AND b.root <> a.root
          AND b.started_at < a.ended_at AND a.started_at < b.ended_at
        GROUP BY 1, 2, 3
        """
      )

    signals =
      for {rows, names} <- [
            {turns, [:plan]},
            {models, [:subagents]},
            {tools, [:skill, :mcp]},
            {spans, [:parallel]}
          ],
          rows = rows |> Enum.filter(& &1.known) |> Enum.group_by(&{&1.person, &1.team}),
          name <- names,
          do: {name, rows}

    base
    |> Enum.group_by(&{&1.person, &1.team}, & &1.root)
    |> Map.new(fn {key, roots} ->
      practices =
        Map.new(signals, fn {name, by_key} ->
          rows = Map.get(by_key, key, [])
          flagged = for r <- rows, Map.fetch!(r, name), do: r.root
          {Atom.to_string(name), {MapSet.new(rows, & &1.root), MapSet.new(flagged)}}
        end)

      {key, Map.put(practices, :base, MapSet.new(roots))}
    end)
  end
end
