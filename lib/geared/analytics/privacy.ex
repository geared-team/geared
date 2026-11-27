defmodule Geared.Analytics.Privacy do
  @moduledoc """
  The minimum group of a team view. A team number never shows a person
  whom the viewer cannot already see on a person page. So a group of
  people shows its numbers when it has at least
  `config :geared, :min_group_size` distinct people (default 5), or when
  the viewer may see every person of the group (`large_enough?/2`). A
  person is a `user.email` or an account ID, so a session without a person
  adds no one to its team.

  The people that the viewer may see are `filters.visible`
  (`Geared.Accounts.analytics_filters/3`): `:all` for an admin, a lead and
  an install without people, and the own email of a member. A view without
  `visible`, such as the digest and the budget alerts, has no viewer, so
  only the number of people counts. A group without people stays small for
  a viewer who does not see all people, because its data can come from
  anyone.

  The rules:

  - A breakdown by team (`breakdown/4`) shows "Fewer than 5 people"
    instead of the numbers of a small team. When the small teams together
    are large enough, one row "Other teams" shows their combined numbers.
  - No differencing. A total over teams shows only when no team is small,
    or when the small teams together are large enough (`total_shown?/2`).
    Else the total minus the teams that show would give the numbers of the
    small teams.
  - A view for a set of teams, such as one team on the team filter or the
    digest of a team, is a total over these teams (`withheld?/1`). So one
    small team hides the team filter of its own team, and also the total of
    all teams, unless the "Other teams" group is large enough.
  - A view for one agent (`agent` filter) is a total over this agent. The
    other agents of its teams are a total too, because the view of all
    agents minus this view gives them. So the view shows only when both
    totals may show (`withheld?/1`).
  - A view for one person (`person` filter) always shows. The role rules
    decide who may see it.

  `config :geared, :min_group_turns` (default 50) is the minimum number of
  human turns for a share of interaction classes
  (`Geared.Analytics.TurnClasses`). The cells of interaction classes count
  people without the viewer (`withheld/2`).
  """

  alias Geared.Rollups
  alias Geared.Analytics.Overview

  @other "Other teams"

  @doc "The minimum number of distinct people in a group."
  def min_group_size, do: Application.get_env(:geared, :min_group_size, 5)

  @doc "The text that a view shows instead of the numbers of a small group."
  def too_few, do: "Fewer than #{min_group_size()} people"

  @doc "The team name of the combined row of the small teams."
  def other, do: @other

  @doc """
  The people that the viewer of `filters` may see on a person page: `:all`
  or a list. Filters without a viewer give an empty list.
  """
  def visible(filters), do: filters[:visible] || []

  @doc """
  Whether a group of people is large enough to show to a viewer who may
  see `visible` (`visible/1`): at least `min_group_size/0` distinct people,
  or only people in `visible`. `nil` is not a person, so a group without
  people is small unless `visible` is `:all`.
  """
  def large_enough?(people, visible) do
    people = people |> Enum.reject(&is_nil/1) |> Enum.uniq()
    length(people) >= min_group_size() or sees_all?(people, visible)
  end

  defp sees_all?(_people, :all), do: true
  defp sees_all?(people, visible), do: people != [] and Enum.all?(people, &(&1 in visible))

  @doc """
  The distinct people of each team and agent in the filters, for all
  agents, as a map from `{team, agent}` to a list of people. It reads the
  session rollups, so it follows the window and the team and person
  filters of the view. A view for one person needs no people, so it gets
  an empty map.

  `deliveries` lists the `{team, agent}` of the deliveries and the
  resolved pull requests of the window for all agents
  (`Geared.Analytics.Overview.delivery_teams/1`). A pair without a session
  in the window has no people, but `withheld?/2` counts its team, so every
  view counts a team the same way as the overview. `team_people/2` does
  not need them.
  """
  def cells(%{person: person}, _deliveries) when is_binary(person), do: %{}

  def cells(filters, deliveries) do
    sessions =
      Rollups.all(
        "session_hours",
        Map.put(filters, :agent, nil),
        """
        SELECT team, agent, coalesce(array_agg(DISTINCT person) FILTER (WHERE person IS NOT NULL), '{}') AS people
        FROM rows GROUP BY team, agent
        """
      )
      |> Map.new(&{{&1.team, &1.agent}, &1.people})

    deliveries |> Map.new(&{&1, []}) |> Map.merge(sessions)
  end

  @doc """
  The distinct people of each team in the filters, after the agent filter,
  as a map from the team (nil for rows without `team.name`) to a list of
  people. A team that is not in the map has no people. `cells` is
  `cells/2` for the same filters.
  """
  def team_people(filters), do: team_people(filters, cells(filters, []))
  def team_people(filters, cells), do: people_where(cells, &in_view?(filters, &1))

  defp in_view?(filters, agent), do: is_nil(filters[:agent]) or agent == filters[:agent]

  # The people of each team over the agents for which `agent?` is true.
  defp people_where(cells, agent?) do
    for {{team, agent}, people} <- cells, agent?.(agent), reduce: %{} do
      acc -> Map.update(acc, team, people, &Enum.uniq(&1 ++ people))
    end
  end

  @doc """
  Whether a total over the teams in `people` (team => people) may show to
  a viewer who may see `visible`: no team is small, or the small teams
  together are large enough (`large_enough?/2`).
  """
  def total_shown?(people, visible) do
    small = people |> Map.values() |> Enum.reject(&large_enough?(&1, visible))
    small == [] or large_enough?(Enum.concat(small), visible)
  end

  @doc """
  Whether a view with these filters shows no numbers, because its total
  would point at a small group (see the module doc). A view for one person
  always shows. `cells` is `cells/2` for the same filters, with the
  deliveries of all agents.

  The view and the other agents of its teams must both pass
  `total_shown?/2`. The other agents are the view without its agent filter
  minus the view, so the view of all agents minus this view cannot give a
  small group. Without an agent filter, there are no other agents. A team
  in the team filter is in the total also without sessions, because its
  pull requests can still count.
  """
  def withheld?(%{person: person}) when is_binary(person), do: false
  def withheld?(filters), do: withheld?(filters, cells(filters, Overview.delivery_teams(filters)))

  def withheld?(%{person: person}, _cells) when is_binary(person), do: false

  def withheld?(filters, cells) do
    named = if is_list(filters.teams), do: Map.new(filters.teams, &{&1, []}), else: %{}
    view = Map.merge(named, team_people(filters, cells))
    others = people_where(cells, &(not in_view?(filters, &1)))
    visible = visible(filters)
    not (total_shown?(view, visible) and total_shown?(others, visible))
  end

  @doc """
  Applies the minimum group to the rows of a breakdown by team for a
  viewer who may see `visible` (`large_enough?/2`). Each row is a map with
  a `team` key, and `people` maps each team to its people. A team that is
  not in `people` has no people.

  Returns `{rows, total_shown?}`. A row of a small team becomes
  `%{team: team, withheld: :people}`. When the small teams together are
  large enough, `other.(small_teams)` builds one more row, with the team
  `other/0`, and the total of the breakdown may show. Without small teams,
  the rows stay as they are.
  """
  def breakdown(rows, people, other, visible) do
    people = Map.new(rows, &{&1.team, Map.get(people, &1.team, [])})
    small = for {team, ps} <- people, not large_enough?(ps, visible), do: team

    rows =
      Enum.map(rows, fn row ->
        if row.team in small, do: %{team: row.team, withheld: :people}, else: row
      end)

    cond do
      small == [] -> {rows, true}
      total_shown?(people, visible) -> {rows ++ [Map.put(other.(small), :team, @other)], true}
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
