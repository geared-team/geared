defmodule Geared.Analytics.SlipFlow do
  @moduledoc """
  What happened to the agent pull requests of a window, for the drill of
  the delivery page. The pull requests are those of
  `Geared.Analytics.Outcomes.outcomes/1`: a pull request counts when one
  of its links is in the window. Direct pushes are not in it.

  Columns:

  1. Agent pull requests.
  2. First pass (no commit after the pull request opened), follow-up
     commits, or not known (not synced, or GitHub did not say).
  3. Merged, closed, or open (also not synced yet).
  """

  @doc """
  One flow for each row of `outcomes/1`, in the same order: its path
  through the columns (`keys`).
  """
  def flows(rows) do
    for r <- rows, do: %{keys: ["opened", commits(r.pr), state(r.pr)]}
  end

  defp commits(%{commits_after_open: 0}), do: "first_pass"
  defp commits(%{commits_after_open: n}) when is_integer(n), do: "follow_up"
  defp commits(_), do: "unknown"

  defp state(%{state: state}) when state in ["merged", "closed"], do: state
  defp state(_), do: "open"

  @nodes %{
    "opened" => "Agent pull requests",
    "first_pass" => "First pass",
    "follow_up" => "Follow-up commits",
    "unknown" => "Commits not known",
    "merged" => "Merged",
    "open" => "Open or not synced",
    "closed" => "Closed"
  }

  @order ~w(opened first_pass follow_up unknown merged open closed)

  @doc "The label of a node key, for example `\"Merged\"` for `merged`."
  def node_label(key), do: Map.fetch!(@nodes, key)

  @doc "The node keys, in the order of the columns."
  def node_keys, do: @order
end
