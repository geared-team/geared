defmodule Geared.Analytics.SessionList do
  @moduledoc """
  The main sessions of a window, for the sessions page and its CSV export.

  - A main session includes its subagent threads (`root` of the rollups),
    as in the waste list and the session count of the people page.
  - A session is in the list when it has an event in the window. Its start,
    duration, cost and commits count only its rows in the window.
    `started_local` is the start in the dashboard time zone.
  - Human time is the human time of `Geared.Analytics.Timing` in the
    window: the engaged spans of the session (`session_spans`).
  - Pull requests: the distinct pull requests that the session linked, at
    any time.
  - Model: the main model, the model of the session with the most cost in
    the window, or with the most requests when no request has a price.
    `other_models` are the other models of the session in the same order.
    The sessions of a model filter (`Geared.Analytics.model_session_costs/2`)
    have a request on that model, so it can be one of the other models.
  - Mode: `interactive` or `autonomous` (`Geared.Analytics.Modes`).
  - Outcome: `pull_request` with a linked pull request, else `commit` with
    a commit, else `no_commit`.
  - `sessions`: the sessions behind a count of another page, from the
    module that made the count (a drill link, `GearedWeb.SessionsLive`).
    A main session is in the list when it or one of its subagent threads
    is in the list.
  - `shares`: the part of the cost of each main session that a drill
    link counts, when its dimension splits the cost of a session (a model,
    a repository or an issue). `share` is the sum of the parts of the sessions in
    the list, so it is the number of the link.
  """

  alias Geared.Rollups

  @sorts ~w(session_id started person team agent model mode outcome duration human cost commits pull_requests)

  def modes, do: ~w(interactive autonomous)
  def outcomes, do: ~w(pull_request commit no_commit)

  @doc """
  The sessions in the filters. `opts`:

  - `mode` and `outcome`: nil for all.
  - `sessions`: a list of session IDs, or nil for all.
  - `shares`: a map of main session IDs to costs, or nil.
  - `sort` (a column, default `started`) and `dir` (`asc` or `desc`). A
    session without a value sorts last, and the session ID breaks ties.
  - `limit` (nil for all rows) and `offset`.

  Returns the `rows`, the `total` count of the sessions, their `cost`, the
  part of it that is `estimated` from tokens and list prices, and the sum
  of their `shares` as `share` (nil without one). Each row has its `cost`
  and `estimated` too.
  """
  def list(filters, opts \\ []) do
    sort = if opts[:sort] in @sorts, do: opts[:sort], else: "started"
    dir = if opts[:dir] == "asc", do: "ASC", else: "DESC"

    {share_ids, share_costs} = Enum.unzip(opts[:shares] || %{})

    # For one person, look up links by session. Across the organization,
    # scanning the links once avoids an index lookup for every session.
    links = if filters[:person], do: "AND session_id IN (SELECT session_id FROM g)", else: ""

    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        , g AS MATERIALIZED (
          SELECT root AS session_id, min(first) AS started, max(last) AS ended,
            max(person) AS person, max(team) AS team, max(agent) AS agent,
            bool_or(interactive) AS interactive, sum(cost) AS cost,
            sum(estimated_cost) AS estimated, coalesce(sum(commits), 0) AS commits
          FROM rows GROUP BY root
          HAVING sum(events) > 0
            AND ($14::text[] IS NULL OR root = ANY($14) OR bool_or(session_id = ANY($14)))
        ), h AS MATERIALIZED (
          SELECT root AS session_id,
            sum(extract(epoch FROM least(ended_at, $2::timestamp) - greatest(started_at, $1::timestamp))) AS human
          FROM spans WHERE ended_at > $1::timestamp AND started_at < $2::timestamp
          GROUP BY root
        ), m AS MATERIALIZED (
          SELECT session_id, array_agg(model ORDER BY cost DESC NULLS LAST, requests DESC, model) AS models
          FROM (
            SELECT root AS session_id, model, sum(cost) AS cost, sum(requests) AS requests
            FROM models WHERE model IS NOT NULL AND root IN (SELECT session_id FROM g)
            GROUP BY root, model
          ) t GROUP BY session_id
        ), l AS MATERIALIZED (
          SELECT session_id, count(DISTINCT data->>'url') AS prs FROM events
          WHERE kind = 'pull_request' #{links} GROUP BY session_id
        ), s AS (
          SELECT * FROM unnest($15::text[], $16::float8[]) AS s(session_id, share)
        ), x AS (
          SELECT g.session_id, g.started,
            (g.started AT TIME ZONE 'UTC') AT TIME ZONE $13 AS started_local,
            g.person, g.team, g.agent,
            m.models[1] AS model, coalesce(m.models[2:], '{}') AS other_models,
            CASE WHEN g.interactive THEN 'interactive' ELSE 'autonomous' END AS mode,
            extract(epoch FROM g.ended - g.started) AS duration,
            coalesce(h.human, 0) AS human, g.cost, g.estimated, g.commits,
            coalesce(l.prs, 0) AS pull_requests,
            CASE WHEN l.prs > 0 THEN 'pull_request' WHEN g.commits > 0 THEN 'commit'
              ELSE 'no_commit' END AS outcome, s.share
          FROM g LEFT JOIN h USING (session_id) LEFT JOIN l USING (session_id)
            LEFT JOIN m USING (session_id) LEFT JOIN s USING (session_id)
        )
        SELECT *, count(*) OVER () AS total, sum(cost) OVER () AS total_cost,
          sum(estimated) OVER () AS total_estimated, sum(share) OVER () AS total_share FROM x
        WHERE ($9::text IS NULL OR mode = $9) AND ($10::text IS NULL OR outcome = $10)
        ORDER BY #{sort} #{dir} NULLS LAST, session_id
        LIMIT $11 OFFSET $12
        """,
        [
          opts[:mode],
          opts[:outcome],
          opts[:limit],
          opts[:offset] || 0,
          Geared.Analytics.timezone(),
          opts[:sessions],
          share_ids,
          share_costs
        ],
        also: [spans: "session_spans", models: "session_hour_models"]
      )

    first =
      List.first(rows, %{total: 0, total_cost: nil, total_estimated: nil, total_share: nil})

    %{
      rows:
        Enum.map(rows, fn r ->
          r
          |> Map.drop([:total, :total_cost, :total_estimated, :total_share, :share])
          |> Map.update!(:started, &DateTime.from_naive!(&1, "Etc/UTC"))
        end),
      total: first.total,
      cost: first.total_cost,
      estimated: first.total_estimated,
      share: first.total_share
    }
  end
end
