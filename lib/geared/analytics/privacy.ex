defmodule Geared.Analytics.Privacy do
  @moduledoc """
  The minimum group of a team view. A view that describes a group of
  people shows numbers only when the group has at least
  `config :geared, :min_group_size` distinct people (default 5). Below that
  size, a number can point at one person. A person is a `user.email` or an
  account ID, so a session without a person adds no one to its team.

  The rules:

  - A breakdown by team (`breakdown/3`) shows "Fewer than 5 people"
    instead of the numbers of a small team. When the small teams together
    have enough people, one row "Other teams" shows their combined numbers.
  - No differencing. A total over teams shows only when no team is small,
    or when the small teams together have enough people
    (`total_shown?/1`). Else the total minus the teams that show would give
    the numbers of the small teams.
  - A view for a set of teams, such as one team on the team filter or the
    digest of a team, is a total over these teams (`withheld?/1`). So one
    small team hides the team filter of its own team, and also the total of
    all teams, unless the "Other teams" group is large enough.
  - A view for one person (`person` filter) always shows. The role rules
    decide who may see it.

  `config :geared, :min_group_turns` (default 50) is the minimum number of
  human turns for a share of interaction classes
  (`Geared.Analytics.TurnClasses`).
  """

  alias Geared.Rollups

  @other "Other teams"

  @doc "The minimum number of distinct people in a group."
  def min_group_size, do: Application.get_env(:geared, :min_group_size, 5)

  @doc "The text that a view shows instead of the numbers of a small group."
  def too_few, do: "Fewer than #{min_group_size()} people"

  @doc "The team name of the combined row of the small teams."
  def other, do: @other

  @doc """
  Whether a group of people is large enough to show: at least
  `min_group_size/0` distinct people. `nil` is not a person.
  """
  def large_enough?(people) do
    people |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length() >= min_group_size()
  end

  @doc """
  The distinct people of each team in the filters, as a map from the team
  (nil for rows without `team.name`) to a list of people. It reads the
  session rollups, so it follows the window and the team, agent and person
  filters of the view. A team in the team filter without sessions in the
  window has no people, because its pull requests can still count.
  """
  def team_people(filters) do
    named = if is_list(filters.teams), do: Map.new(filters.teams, &{&1, []}), else: %{}

    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT team, coalesce(array_agg(DISTINCT person) FILTER (WHERE person IS NOT NULL), '{}') AS people
      FROM rows GROUP BY team
      """
    )
    |> Map.new(&{&1.team, &1.people})
    |> then(&Map.merge(named, &1))
  end

  @doc """
  Whether a total over the teams in `people` (team => people) may show:
  no team is small, or the small teams together are large enough.
  """
  def total_shown?(people) do
    small = people |> Map.values() |> Enum.reject(&large_enough?/1)
    small == [] or large_enough?(Enum.concat(small))
  end

  @doc """
  Whether a view with these filters shows no numbers, because its total
  would point at a small group (see the module doc). A view for one person
  always shows.
  """
  def withheld?(%{person: person}) when is_binary(person), do: false
  def withheld?(filters), do: not total_shown?(team_people(filters))

  @doc """
  Applies the minimum group to the rows of a breakdown by team. Each row is
  a map with a `team` key, and `people` maps each team to its people. A
  team that is not in `people` has no people.

  Returns `{rows, total_shown?}`. A row of a small team becomes
  `%{team: team, withheld: :people}`. When the small teams together are
  large enough, `other.(small_teams)` builds one more row, with the team
  `other/0`, and the total of the breakdown may show. Without small teams,
  the rows stay as they are.
  """
  def breakdown(rows, people, other) do
    people = Map.new(rows, &{&1.team, Map.get(people, &1.team, [])})
    small = for {team, ps} <- people, not large_enough?(ps), do: team

    rows =
      Enum.map(rows, fn row ->
        if row.team in small, do: %{team: row.team, withheld: :people}, else: row
      end)

    cond do
      small == [] -> {rows, true}
      total_shown?(people) -> {rows ++ [Map.put(other.(small), :team, @other)], true}
      true -> {rows, false}
    end
  end

  @doc "The minimum number of human turns in a cell of interaction classes."
  def min_group_turns, do: Application.get_env(:geared, :min_group_turns, 50)

  @doc """
  Why a cell of interaction classes shows no numbers: `:people` when it
  has fewer than `min_group_size/0` distinct people, `:turns` when it has
  fewer than `min_group_turns/0` human turns, else nil.
  """
  def withheld(people, turns) do
    cond do
      people < min_group_size() -> :people
      turns < min_group_turns() -> :turns
      true -> nil
    end
  end
end
