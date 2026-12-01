defmodule Geared.Analytics.SlipFlow do
  @moduledoc """
  What happened to the agent pull requests of a window, for the path of
  the delivery page and its drill. The pull requests are those of
  `Geared.Analytics.Outcomes.outcomes/1`:
  a pull request counts when one of its links is in the window. Direct
  pushes are not in it.

  Columns:

  1. Agent pull requests.
  2. First pass (no commit after the pull request opened), follow-up
     commits, or not known (not synced, or GitHub did not say).
  3. Merged, closed, or open (also not synced yet).
  4. The checks on the merge commit: passed, failed, or none.
  5. Production, for a repository with a successful production
     deployment: reached production or not yet. Other repositories have no
     deployment data.
  6. The end, by the escape rule of the repository
     (`Geared.Outcomes.Deployments.escaped?/2`): held, reverted, rolled
     back (also a failed deployment), or failed checks (only under the
     merge rule, where failed checks on the merge commit are an escape).

  A pull request that did not merge goes on through "Not merged". The ends
  reverted, rolled back and failed checks add up to the escaped pull
  requests.
  """

  import Ecto.Query
  alias Geared.Repo
  alias Geared.Outcomes.Deployments

  @doc """
  One flow for each row of `outcomes/1`, in the same order: its path
  through the columns (`keys`) and whether it `escaped`.
  """
  def flows(rows) do
    deploy_repos = Deployments.deploy_repos()
    merged = for r <- rows, r.pr && r.pr.state == "merged" && r.pr.merge_commit_sha, do: r.pr
    production = production(merged)

    for r <- rows do
      pr = r.pr
      merged? = pr != nil and pr.state == "merged"

      delivery =
        if merged?,
          do:
            Map.merge(
              %{repo: pr.repo, reverted_at: pr.reverted_at, checks: pr.merge_checks},
              Map.get(production, {pr.repo, pr.merge_commit_sha}, %{reached_at: nil, escape: nil})
            )

      %{
        keys: [
          "opened",
          commits(pr),
          state(pr),
          if(merged?, do: checks(pr.merge_checks), else: "not_merged"),
          if(merged?, do: deployed(delivery, deploy_repos), else: "not_merged"),
          if(merged?, do: ending(delivery, deploy_repos), else: "not_merged")
        ],
        escaped: merged? and Deployments.escaped?(delivery, deploy_repos)
      }
    end
  end

  defp production([]), do: %{}

  defp production(prs) do
    shas = Enum.map(prs, & &1.merge_commit_sha)

    from(d in "delivery_production",
      where: d.sha in ^shas,
      select: {{d.repo, d.sha}, %{reached_at: d.reached_at, escape: d.escape}}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp commits(%{commits_after_open: 0}), do: "first_pass"
  defp commits(%{commits_after_open: n}) when is_integer(n), do: "follow_up"
  defp commits(_), do: "unknown"

  defp state(%{state: state}) when state in ["merged", "closed"], do: state
  defp state(_), do: "open"

  defp checks("success"), do: "checks_passed"
  defp checks("failure"), do: "checks_failed"
  defp checks(_), do: "no_checks"

  defp deployed(d, deploy_repos) do
    cond do
      not MapSet.member?(deploy_repos, d.repo) -> "no_deploy_data"
      d.reached_at -> "production"
      true -> "not_deployed"
    end
  end

  defp ending(d, deploy_repos) do
    escape =
      cond do
        MapSet.member?(deploy_repos, d.repo) -> d.escape
        d.reverted_at -> "reverted"
        d.checks == "failure" -> "failed_checks"
        true -> nil
      end

    case escape do
      nil -> "held"
      e when e in ["reverted", "failed_checks"] -> e
      _ -> "rolled_back"
    end
  end

  @nodes %{
    "opened" => "Agent pull requests",
    "first_pass" => "First pass",
    "follow_up" => "Follow-up commits",
    "unknown" => "Commits not known",
    "merged" => "Merged",
    "open" => "Open or not synced",
    "closed" => "Closed",
    "checks_passed" => "Checks passed",
    "no_checks" => "No checks",
    "checks_failed" => "Checks failed",
    "production" => "Reached production",
    "not_deployed" => "Not in production yet",
    "no_deploy_data" => "No deployment data",
    "held" => "Not reverted or failed",
    "reverted" => "Reverted",
    "rolled_back" => "Rolled back",
    "failed_checks" => "Failed checks after the merge",
    "not_merged" => "Not merged"
  }

  @order ~w(opened first_pass follow_up unknown merged open closed checks_passed no_checks checks_failed production not_deployed no_deploy_data held reverted rolled_back failed_checks not_merged)

  @doc "The label of a node key, for example `\"Merged\"` for `merged`."
  def node_label(key), do: Map.fetch!(@nodes, key)

  @doc "The node keys, in the order of the columns."
  def node_keys, do: @order
end
