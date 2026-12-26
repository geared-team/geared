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
  @pending ~w(open commit_only)
  @groups %{
    "all" => @waste,
    "total" => ~w(merged open commit_only closed no_commit_code no_commit_other),
    "in_progress" => @pending,
    "merged" => ["merged"],
    "closed" => ["closed"],
    "no_commit_code" => ["no_commit_code"],
    "no_commit_other" => ["no_commit_other"]
  }

  @doc "Spend by outcome. Each row counts distinct main sessions, including the total."
  def outcomes(filters) do
    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        #{ctes()}
        , amounts AS (
          SELECT root, sum(cost) AS cost FROM d GROUP BY root
        ), parts AS (
          SELECT root, CASE WHEN outcome = ANY($9::text[]) THEN 'in_progress' ELSE outcome END AS outcome,
            cost * share AS cost
          FROM amounts JOIN o USING (root)
        )
        SELECT coalesce(outcome, 'total') AS outcome, count(DISTINCT root) AS sessions, coalesce(sum(cost), 0) AS cost
        FROM parts GROUP BY GROUPING SETS ((outcome), ())
        """,
        [@pending]
      )

    Map.new(rows, &{&1.outcome, &1})
  end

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
  The main sessions with spend on one outcome, with
  the cost of that outcome. With `"all"`, the sessions
  with spend on any waste outcome, with the cost of all of them: the
  costs add up to `waste/1`.

  `opts`: `sort` (a column, default `cost`) and `dir` (default `desc`),
  `limit` (nil for all rows) and `offset`. The session ID breaks ties.
  Each row has the count of all `sessions` and their `total` cost.
  """
  def sessions(filters, kind, opts \\ []) when is_map_key(@groups, kind) do
    keys = Map.fetch!(@groups, kind)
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

  @doc "One page of spend paths. The remaining sources retain their full outcome totals."
  def paths(filters, dimension, search, offset, limit) do
    {source, prompts, join, extra, target} =
      case dimension do
        :team ->
          {"d.team", "0", "", [], "NULL::text"}

        :person ->
          {"d.person", "0", "", [], "NULL::text"}

        :session ->
          {"d.root", "coalesce(t.prompts, 0)",
           "LEFT JOIN (SELECT root, count(*) AS prompts FROM turns WHERE started_at >= $1 AND NOT agent_started GROUP BY root) t USING (root)",
           [also: [turns: "session_turns"]], "o.url"}
      end

    Rollups.all(
      "session_hours",
      filters,
      """
      #{ctes()}
      , parts AS (
        SELECT #{source} AS name, #{prompts} AS prompts, o.outcome = 'merged' AS merged,
          CASE WHEN o.outcome = 'merged' THEN #{target} END AS url,
          sum(d.cost * o.share) AS amount
        FROM d JOIN o USING (root) #{join}
        GROUP BY 1, 2, 3, 4
      ), totals AS (
        SELECT *, sum(amount) OVER (PARTITION BY name) AS total,
          ($9::text = '' OR strpos(lower(coalesce(name, '')), lower($9)) > 0) AS hit
        FROM parts
      ), ranked AS (
        SELECT *, dense_rank() OVER (ORDER BY hit DESC, total DESC, name) AS pos
        FROM totals
      ), page AS (
        SELECT *, hit AND pos > $10::bigint AND pos <= $10 + $11::bigint AS shown,
          CASE WHEN hit THEN pos ELSE 0 END AS matches
        FROM ranked
      ), named_links AS (
        SELECT url FROM page WHERE shown AND url IS NOT NULL
        GROUP BY url ORDER BY sum(amount) DESC, url LIMIT 12
      )
      SELECT shown, CASE WHEN shown THEN name END AS name, merged,
        CASE WHEN shown AND url IN (SELECT url FROM named_links) THEN url END AS url, max(prompts) AS prompts,
        max(matches) AS matches, sum(amount) AS amount
      FROM page GROUP BY 1, 2, 3, 4
      ORDER BY amount DESC
      """,
      [search, offset, limit],
      extra
    )
  end

  def other_sessions(filters) do
    Rollups.all("session_hours", filters, """
    #{ctes()}
    SELECT d.root AS session_id, sum(d.cost * o.share) AS amount
    FROM d JOIN o USING (root) WHERE o.outcome <> 'merged'
    GROUP BY d.root ORDER BY amount DESC, d.root LIMIT 10
    """)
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
      SELECT root, team, agent, person, sum(cost) AS cost
      FROM rows WHERE requests > 0 AND cost <> 0
      GROUP BY 1, 2, 3, 4
    ), l AS (
      SELECT DISTINCT session_id AS root, data->>'url' AS url FROM events
      WHERE kind = 'pull_request' AND session_id IN (SELECT root FROM d)
    ), n AS (
      SELECT root, count(*)::float8 AS links FROM l GROUP BY root
    ), o AS (
      SELECT l.root, l.url,
        CASE WHEN p.state IN ('merged', 'closed') THEN p.state ELSE 'open' END AS outcome,
        1 / n.links AS share
      FROM l JOIN n USING (root)
      LEFT JOIN pull_requests p ON p.url = l.url
      UNION ALL
      SELECT root, NULL AS url,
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
