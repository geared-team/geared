defmodule Geared.Annotations.Reach do
  @moduledoc """
  Reach of a change: the share of the active people of the teams with the
  change who used what the change rolls out (`Geared.Annotations.Annotation`).

  - Active people: the people of `Geared.Analytics.People.people/1`, the
    same count as the "Active people" row of the comparison.
  - Used, in the window:
    - a skill: a session with a run of the skill, as on the skills page
      (`Geared.Analytics.Skills.session_ids/2`).
    - a model: a request to the model.
    - a permission rule: a decision on the tool and the command prefix
      that a rule made, not a person. Before the rule, a person approves
      by hand, so the decisions by hand do not count.
    - a configuration: a session that starts with the fingerprint.
  - Only active people count as users, so reach is never above 100%.

  The gate (`gate/1`) waits for the effect until reach in the after window
  is at least the configured share of the active people (`config :geared,
  :reach_gate`). If 2 of 10 people use a new skill, the team effect is
  about 5 times smaller, so an effect without reach says little.
  """

  alias Geared.Rollups
  alias Geared.Analytics.Skills

  @gate Application.compile_env!(:geared, :reach_gate)

  @doc "The gate: the share of the active people in percent, with its version."
  def gate_percent, do: @gate[:percent]
  def gate_version, do: @gate[:version]

  @doc """
  The reach of `annotation` in one window, from its analytics `filters`
  and the `active` people of the window. Nil when the annotation rolls out
  nothing that Geared can see.
  """
  def window(%{rollout_kind: nil}, _filters, _active), do: nil

  def window(annotation, filters, active) do
    active = MapSet.new(active)
    users = annotation |> users(filters) |> MapSet.new() |> MapSet.intersection(active)
    %{users: MapSet.size(users), active: MapSet.size(active)}
  end

  @doc """
  The gate for a reach `%{after: %{users, active}}`: `:unknown` without a
  reach, `:open` when the users are at least the gate share of the active
  people, else `:waits`. A window without active people waits.
  """
  def gate(nil), do: :unknown

  def gate(%{after: %{users: users, active: active}}) when active > 0,
    do: if(users * 100 >= @gate[:percent] * active, do: :open, else: :waits)

  def gate(%{after: _}), do: :waits

  defp users(%{rollout_kind: "skill", rollout_name: skill}, filters),
    do: session_people(filters, Skills.session_ids(filters, skill))

  defp users(%{rollout_kind: "config", rollout_name: fingerprint}, filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT DISTINCT person FROM rows
      WHERE person IS NOT NULL AND session_id IN (
        SELECT session_id FROM events
        WHERE kind = 'session_config' AND data->>'fingerprint' = $9 AND time >= $1 AND time < $2
      )
      """,
      [fingerprint]
    )
    |> Enum.map(& &1.person)
  end

  defp users(%{rollout_kind: "model", rollout_name: model}, filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      "SELECT DISTINCT person FROM rows WHERE person IS NOT NULL AND model = $9 AND requests > 0",
      [model]
    )
    |> Enum.map(& &1.person)
  end

  defp users(%{rollout_kind: "rule", rollout_name: tool, rollout_command: command}, filters) do
    Rollups.all(
      "session_hour_decisions",
      filters,
      """
      SELECT DISTINCT person FROM rows
      WHERE person IS NOT NULL AND tool = $9 AND ($10::text IS NULL OR command = $10)
        AND automatic + rejected_by_rule > 0
      """,
      [tool, command]
    )
    |> Enum.map(& &1.person)
  end

  defp session_people(_filters, []), do: []

  defp session_people(filters, ids) do
    Rollups.all(
      "session_hours",
      filters,
      "SELECT DISTINCT person FROM rows WHERE person IS NOT NULL AND session_id = ANY($9)",
      [ids]
    )
    |> Enum.map(& &1.person)
  end

  @doc """
  The values that the data has for each kind in `filters`, for the form:
  skill names, model names, rules as `{tool, command}` and configurations
  as `{fingerprint, parts}`, the most used first, and the people with a
  session (`person`), the most sessions first, for the person of a change.
  Pass the filters of the viewer.
  """
  def known(filters) do
    skills =
      (Enum.map(Skills.installed(filters), & &1.name) ++
         Enum.map(Skills.used(filters), & &1.skill))
      |> Enum.reject(&is_nil/1)
      |> Enum.frequencies()
      |> by_count()

    models =
      Rollups.all(
        "session_hour_models",
        filters,
        "SELECT model AS value, sum(requests) AS n FROM rows WHERE model IS NOT NULL GROUP BY 1"
      )
      |> Map.new(&{&1.value, &1.n})
      |> by_count()

    rules =
      Rollups.all(
        "session_hour_decisions",
        filters,
        "SELECT tool, command, sum(decisions) AS n FROM rows WHERE tool IS NOT NULL GROUP BY 1, 2"
      )
      |> Map.new(&{{&1.tool, &1.command}, &1.n})
      |> by_count()

    configs =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT data->>'fingerprint' AS fingerprint, (array_agg(data->'parts'))[1] AS parts,
          count(DISTINCT session_id) AS n
        FROM events
        WHERE kind = 'session_config' AND time >= $1 AND time < $2
          AND session_id IN (SELECT session_id FROM rows)
        GROUP BY 1
        """
      )
      |> Map.new(&{{&1.fingerprint, Map.keys(&1.parts || %{}) |> Enum.sort()}, &1.n})
      |> by_count()

    people =
      Rollups.all(
        "session_hours",
        filters,
        "SELECT person AS value, count(DISTINCT root) AS n FROM rows WHERE person IS NOT NULL GROUP BY 1"
      )
      |> Map.new(&{&1.value, &1.n})
      |> by_count()

    %{skill: skills, model: models, rule: rules, config: configs, person: people}
  end

  defp by_count(counts),
    do: counts |> Enum.sort_by(fn {value, n} -> {-n, value} end) |> Enum.map(&elem(&1, 0))
end
