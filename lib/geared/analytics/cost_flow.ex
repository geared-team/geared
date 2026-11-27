defmodule Geared.Analytics.CostFlow do
  @moduledoc """
  Where the spend of a window went, in dollars, for the Cost Sankey.

  Columns:

  1. All spend: the cost of all model requests in the window.
  2. A breakdown of the spend: work type (`Geared.Analytics.Attention.work_types/1`),
     team or agent. A breakdown by thread (main, subagent, overhead) needs
     `session_hour_models`, which has no day rows: it made this query about
     twice as slow on the scale data, so it is not here.
  3. The outcome of the main session: a pull request (merged, open or not
     synced, closed), a commit without a pull request, or no commit. The
     cost of a session is split evenly across its pull requests. A session
     with no commit is "code" when its work type is code, else "other work".
  4. After the merge: reverted, rewritten within 30 days, still in the
     default branch, or not measured yet. Spend that did not merge goes on
     as "Not merged".

  Waste needs the intent to write code: a code session with no commit, a
  closed pull request, a reverted pull request, and the share of the added
  lines of a merged pull request that are no longer in the default branch
  at the last survival check of at most 30 days after the merge. A revert
  wins over the survival check. A research, operations, reading or chat
  session without a commit is not waste.
  """

  alias Geared.Rollups
  alias Geared.Analytics.{Privacy, Sankey}

  @dims ~w(type team agent)a
  @waste ~w(no_commit_code closed rewritten reverted)

  @doc "The breakdowns of the second column."
  def dims, do: @dims

  @doc "The outcome and after-merge keys that are waste."
  def waste_keys, do: @waste

  @doc """
  The spend of the window at its finest grain: one row for each work type,
  team, agent, outcome and after-merge state, with its cost.
  `chart/2` builds the Sankey of one breakdown from these rows.
  """
  def rows(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      #{ctes()}
      SELECT s.type, d.team, d.agent, o.outcome, o.after, sum(d.cost * o.share) AS cost
      FROM d JOIN s USING (root) JOIN o USING (root)
      GROUP BY 1, 2, 3, 4, 5
      """
    )
  end

  @doc """
  The rows of `rows/1` for the breakdown by team, under the minimum group
  (`Geared.Analytics.Privacy.breakdown/4`): the rows of a small team go
  to the team `Privacy.other/0`. Returns nil when the small teams together
  are too small, because then the team column would show them. A view for
  one person keeps its rows.
  """
  def team_rows(rows, %{person: person}) when is_binary(person), do: rows

  def team_rows(rows, filters) do
    teams = rows |> Enum.map(& &1.team) |> Enum.uniq() |> Enum.map(&%{team: &1})

    {teams, total_shown?} =
      Privacy.breakdown(
        teams,
        Privacy.team_people(filters),
        fn _ -> %{} end,
        Privacy.visible(filters)
      )

    small = for %{withheld: _, team: team} <- teams, do: team

    if total_shown? do
      Enum.map(rows, fn r -> if r.team in small, do: %{r | team: Privacy.other()}, else: r end)
    end
  end

  @doc """
  The main sessions with spend on one waste outcome (`waste_keys/0`), the
  largest first, with the cost of that outcome. The costs of all sessions
  add up to the waste node of `chart/2` for the same filters.
  """
  def sessions(filters, waste, limit \\ 100) when waste in @waste do
    Rollups.all(
      "session_hours",
      filters,
      """
      #{ctes()}
      SELECT d.root AS session_id, max(s.type) AS type, max(d.team) AS team, max(d.agent) AS agent,
        sum(d.cost * o.share) AS cost, count(*) OVER () AS sessions,
        sum(sum(d.cost * o.share)) OVER () AS total
      FROM d JOIN s USING (root) JOIN o USING (root)
      WHERE o.outcome = $9 OR o.after = $9
      GROUP BY d.root
      ORDER BY 5 DESC, 1
      LIMIT $10
      """,
      [waste, limit]
    )
  end

  # `s`: the work type and the commit of each main session in the window.
  # `d`: the cost by main session, team and agent. `o`: the share
  # of each main session in each outcome and after-merge state.
  defp ctes do
    """
    , s AS (
      SELECT root, bool_or(committed) AS committed,
        CASE
          WHEN bool_or(committed) THEN 'code'
          WHEN sum(tool_calls) = 0 THEN 'chat'
          WHEN sum(edit_calls) > 0 THEN 'code'
          WHEN sum(web_calls) * 3 >= sum(tool_calls) THEN 'research'
          WHEN sum(shell_calls) > 0 THEN 'operations'
          ELSE 'reading'
        END AS type
      FROM rows GROUP BY root HAVING sum(events) > 0
    ), d AS (
      SELECT root, team, agent, sum(cost) AS cost
      FROM rows WHERE cost > 0
      GROUP BY 1, 2, 3
    ), l AS (
      SELECT DISTINCT session_id AS root, data->>'url' AS url FROM events
      WHERE kind = 'pull_request' AND session_id IN (SELECT root FROM d)
    ), n AS (
      SELECT root, count(*)::float8 AS links FROM l GROUP BY root
    ), pr AS (
      SELECT l.root, 1 / n.links AS share, p.state, p.reverted_at, sv.survival
      FROM l JOIN n USING (root)
      LEFT JOIN pull_requests p ON p.url = l.url
      LEFT JOIN LATERAL (
        SELECT least(x.surviving_lines::float8 / p.additions, 1) AS survival
        FROM pull_request_survival x
        WHERE x.pull_request_id = p.id AND x.age_days <= 30 AND p.additions > 0
        ORDER BY x.age_days DESC LIMIT 1
      ) sv ON true
    ), o AS (
      SELECT root, 'merged' AS outcome, a.after, share * a.part AS share
      FROM pr CROSS JOIN LATERAL (VALUES
        ('reverted', CASE WHEN reverted_at IS NOT NULL THEN 1.0 END),
        ('kept', CASE WHEN reverted_at IS NULL THEN survival END),
        ('rewritten', CASE WHEN reverted_at IS NULL THEN 1 - survival END),
        ('unmeasured', CASE WHEN reverted_at IS NULL AND survival IS NULL THEN 1.0 END)
      ) a(after, part)
      WHERE state = 'merged' AND a.part > 0
      UNION ALL
      SELECT root, CASE WHEN state = 'closed' THEN 'closed' ELSE 'open' END, 'not_merged', share
      FROM pr WHERE state IS DISTINCT FROM 'merged'
      UNION ALL
      SELECT root,
        CASE WHEN committed THEN 'commit_only' WHEN type = 'code' THEN 'no_commit_code' ELSE 'no_commit_other' END,
        'not_merged', 1.0
      FROM s WHERE root NOT IN (SELECT root FROM n)
    )
    """
  end

  @outcomes [
    {"merged", "Merged", :neutral},
    {"open", "Pull request open or not synced", :neutral},
    {"commit_only", "Commit, no pull request", :neutral},
    {"closed", "Pull request closed", :waste},
    {"no_commit_code", "Code, no commit", :waste},
    {"no_commit_other", "Other work, no commit", :neutral}
  ]

  @afters [
    {"kept", "Still in the default branch", :neutral},
    {"unmeasured", "Not measured yet", :neutral},
    {"rewritten", "Rewritten within 30 days", :waste},
    {"reverted", "Reverted", :waste},
    {"not_merged", "Not merged", :carry}
  ]

  @doc """
  The Sankey of `rows/1` with `dim` in the second column. `href` makes the
  link of a waste node from its key, or is nil.
  """
  def chart(rows, dim, href \\ nil) when dim in @dims do
    paths = for r <- rows, do: {[:total, Map.get(r, dim), r.outcome, r.after], r.cost}
    names = ["Spend", dim_name(dim), "Outcome", "After the merge"]

    Sankey.build(paths, names, fn
      0, _ -> %{label: "All spend"}
      1, key -> %{label: dim_label(dim, key)}
      2, key -> fixed(@outcomes, key, href)
      3, key -> fixed(@afters, key, href)
    end)
  end

  @steps [
    {"no_commit_code", "Code, no commit", :waste, ~w(no_commit_code)},
    {"closed", "Pull request closed", :waste, ~w(closed)},
    {"reverted", "Reverted", :waste, ~w(reverted)},
    {"rewritten", "Rewritten within 30 days", :waste, ~w(rewritten)},
    {"no_commit_other", "Other work, no commit", :neutral, ~w(no_commit_other)},
    {"unknown", "Outcome not known yet", :neutral, ~w(open commit_only unmeasured)}
  ]

  @doc """
  The spend waterfall of `rows/1`: all spend, then one step down for each
  waste key, one for other work without a commit, and one for the spend
  whose outcome is not known yet (a pull request that is open or not
  synced, a commit without a pull request, a merge that is not measured
  yet). The end is the spend still in the default branch. Each step is the
  sum of the Sankey nodes of its `keys` (`chart/3`), so the end is the
  total minus the steps. `href` makes the link of a waste step from its
  key, or is nil.
  """
  def waterfall(rows, href \\ nil) do
    value = fn keys ->
      rows
      |> Enum.filter(&(&1.outcome in keys or &1.after in keys))
      |> Enum.sum_by(& &1.cost)
    end

    total = Enum.sum_by(rows, & &1.cost)

    {steps, kept} =
      Enum.map_reduce(@steps, total, fn {key, label, tone, keys}, level ->
        v = value.(keys)
        parts = for k <- keys, length(keys) > 1, do: {node_label(k), value.([k])}

        {%{
           key: key,
           label: label,
           tone: tone,
           value: v,
           from: level,
           to: level - v,
           parts: parts,
           href: if(tone == :waste and href, do: href.(key))
         }, level - v}
      end)

    [bar("total", "All spend", total)] ++
      steps ++ [bar("kept", "Still in the default branch", kept)]
  end

  defp bar(key, label, value),
    do: %{
      key: key,
      label: label,
      tone: :total,
      value: value,
      from: 0.0,
      to: value,
      parts: [],
      href: nil
    }

  defp node_label(key) do
    Enum.find_value(@outcomes ++ @afters, fn {k, label, _} -> k == key && label end)
  end

  @doc "The waste in `rows/1`, in USD."
  def waste(rows) do
    rows
    |> Enum.filter(&(&1.outcome in @waste or &1.after in @waste))
    |> Enum.sum_by(& &1.cost)
  end

  defp fixed(list, key, href) do
    {i, {_, label, tone}} =
      list
      |> Enum.with_index()
      |> Enum.find_value(fn {{k, _, _} = n, i} -> k == key && {i, n} end)

    %{label: label, tone: tone, rank: i, href: if(tone == :waste and href, do: href.(key))}
  end

  defp dim_name(:type), do: "Work type"
  defp dim_name(:team), do: "Team"
  defp dim_name(:agent), do: "Agent"

  defp dim_label(:type, key), do: String.capitalize(key)
  defp dim_label(:team, nil), do: "No team"
  defp dim_label(:team, key), do: key
  defp dim_label(:agent, key), do: GearedWeb.Format.agent_label(key)
end
