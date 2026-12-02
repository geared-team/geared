defmodule Geared.Analytics.CostFlow do
  @moduledoc """
  Where the spend of a window went, in dollars, for the spend that never
  reached main (`summary/1`) and its waste drill. Each row of `rows/1` has:

  - The work type (`Geared.Analytics.Attention.work_type_sql/0`), the team
    and the agent of the spend.
  - The outcome of the main session: a pull request (merged, open or not
    synced, closed), a commit without a pull request, or no commit. The
    cost of a session is split evenly across its pull requests. A session
    with no commit is "code" when its work type is code, else "other work".

  Waste needs the intent to write code: a code session with no commit,
  and a closed pull request. A research, operations, reading or chat
  session without a commit is not waste.
  """

  alias Geared.Rollups

  # The outcomes that are waste.
  @waste ~w(no_commit_code closed)

  @doc """
  The spend of the window at its finest grain: one row for each work type,
  team, agent and outcome, with its cost.
  """
  def rows(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      #{ctes()}
      SELECT s.type, d.team, d.agent, o.outcome, sum(d.cost * o.share) AS cost
      FROM d JOIN s USING (root) JOIN o USING (root)
      GROUP BY 1, 2, 3, 4
      """
    )
  end

  @doc """
  The main sessions with spend on one waste outcome, with
  the cost of that outcome. With `"all"`, the sessions
  with spend on any waste outcome, with the cost of all of them: the
  costs add up to `waste/1`.

  `opts`: `sort` (a column, default `cost`) and `dir` (default `desc`),
  `limit` (nil for all rows) and `offset`. The session ID breaks ties.
  Each row has the count of all `sessions` and their `total` cost.
  """
  def sessions(filters, waste, opts \\ []) when waste in ["all" | @waste] do
    keys = if waste == "all", do: @waste, else: [waste]
    sort = if opts[:sort] in ~w(session_id type team agent cost), do: opts[:sort], else: "cost"
    dir = if opts[:dir] == "asc", do: "ASC", else: "DESC"

    Rollups.all(
      "session_hours",
      filters,
      """
      #{ctes()}
      , w AS (
        SELECT d.root AS session_id, max(s.type) AS type, max(d.team) AS team, max(d.agent) AS agent,
          sum(d.cost * o.share) AS cost
        FROM d JOIN s USING (root) JOIN o USING (root)
        WHERE o.outcome = ANY($9::text[])
        GROUP BY d.root
      )
      SELECT *, count(*) OVER () AS sessions, sum(cost) OVER () AS total FROM w
      ORDER BY #{sort} #{dir} NULLS LAST, session_id
      LIMIT $10 OFFSET $11
      """,
      [keys, opts[:limit], opts[:offset] || 0]
    )
  end

  # `s`: the work type and the commit of each main session in the window.
  # `d`: the cost by main session, team and agent, from the rows of the
  # spend of the overview (`requests > 0`), so the totals agree. A row
  # without a cost adds nothing. `o`: the share of each main session in
  # each outcome.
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
      FROM rows WHERE requests > 0 AND cost <> 0
      GROUP BY 1, 2, 3
    ), l AS (
      SELECT DISTINCT session_id AS root, data->>'url' AS url FROM events
      WHERE kind = 'pull_request' AND session_id IN (SELECT root FROM d)
    ), n AS (
      SELECT root, count(*)::float8 AS links FROM l GROUP BY root
    ), o AS (
      SELECT l.root,
        CASE WHEN p.state IN ('merged', 'closed') THEN p.state ELSE 'open' END AS outcome,
        1 / n.links AS share
      FROM l JOIN n USING (root)
      LEFT JOIN pull_requests p ON p.url = l.url
      UNION ALL
      SELECT root,
        CASE WHEN committed THEN 'commit_only' WHEN type = 'code' THEN 'no_commit_code' ELSE 'no_commit_other' END,
        1.0
      FROM s WHERE root NOT IN (SELECT root FROM n)
    )
    """
  end

  @doc """
  The spend that never reached main of `rows/1`: `%{waste, total, share}`,
  in USD. `share` is the waste divided by all spend, nil without spend.
  """
  def summary(rows) do
    total = Enum.sum_by(rows, & &1.cost)
    waste = waste(rows)
    %{waste: waste, total: total, share: if(total > 0, do: waste / total)}
  end

  @doc "The waste in `rows/1`, in USD."
  def waste(rows) do
    rows
    |> Enum.filter(&(&1.outcome in @waste))
    |> Enum.sum_by(& &1.cost)
  end
end
