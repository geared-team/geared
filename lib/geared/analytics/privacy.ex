defmodule Geared.Analytics.Privacy do
  @moduledoc """
  The minimum group of a team view. A cell that describes a group of
  people shows numbers only when the group has at least
  `config :geared, :min_group_size` distinct people (default 5). Below that
  size, a count can point at one person.

  `config :geared, :min_group_turns` (default 50) is the minimum number of
  human turns for a share of interaction classes. No page shows those
  shares yet.

  The adoption breakdown by team uses this rule. Pages that existed before
  it, and the person pages of leads, do not.
  """

  @doc "The minimum number of distinct people in a group."
  def min_group_size, do: Application.get_env(:geared, :min_group_size, 5)

  @doc """
  Whether a group of people is large enough to show: at least
  `min_group_size/0` distinct people. `nil` is not a person.
  """
  def large_enough?(people) do
    people |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length() >= min_group_size()
  end
end
