defmodule Geared.Analytics.Subagents do
  @moduledoc """
  The subagents of the sessions, by type, for the toolset page.

  - Spend and tokens: the requests of the subagent thread in
    `session_hour_models` (`thread` is `subagent`), by `agent_type`. The
    type comes from OpenTelemetry (`Geared.Ingest.Normalize.thread/1`).
    Claude Code 2.1.335 sends the name of a custom agent in `agent.name`
    (test/support/fixtures/claude_mcp_capture.json). A request with only
    the query source `agent:custom` has the type `custom`. A request
    without a type has the type nil.
  - Sessions and people: the main sessions and the people with a request
    of the type.
  - Share of session spend: the spend of the type, divided by the whole
    spend (all threads) of the main sessions with a request of the type.
  - Cache read ratio: cache read tokens divided by all input tokens (input,
    cache read and cache write).
  - Runs: the distinct `agent_id` of the `SubagentStart` hook rows. Only
    the hook sends them. The type of a run is the type of a request with
    the same `agent_id`, so a run and its spend land on one row: the hook
    sends the real name of a custom agent, and a request can have only
    `custom`. A run without such a request keeps the type of the hook.
  - Cost per run: the spend of the type in the main sessions with a
    `SubagentStart` row, divided by the runs. A session without the hook
    has spend and no runs, so it stays out of the cost per run. Nil without
    runs or without that spend.
  """

  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.Query

  @doc "The rows of `moduledoc` for the filters, the most spend first."
  def rows(filters) do
    [threads, runs] =
      [&threads/1, &runs/1]
      |> Task.async_stream(& &1.(filters), timeout: :infinity)
      |> Enum.map(fn {:ok, rows} -> rows end)

    session_cost = Map.new(threads.sessions, &{&1.root, &1.cost || 0.0})
    runs_by_type = Enum.group_by(runs, & &1.agent_type)

    threads.types
    |> Enum.group_by(& &1.agent_type)
    |> Map.merge(Map.new(runs_by_type, fn {type, _} -> {type, []} end), fn _, a, _ -> a end)
    |> Enum.map(fn {type, group} -> row(type, group, session_cost, runs_by_type) end)
    |> Enum.sort_by(&{-(&1.cost || 0.0), -&1.runs, &1.agent_type || ""})
  end

  defp row(type, group, session_cost, runs_by_type) do
    sum = fn key -> Enum.sum_by(group, &(Map.fetch!(&1, key) || 0)) end
    roots = group |> Enum.map(& &1.root) |> Enum.uniq()
    starts = Map.get(runs_by_type, type, [])
    hooked = starts |> MapSet.new(& &1.root)
    run_count = starts |> Enum.map(& &1.agent_id) |> Enum.uniq() |> length()
    cost = if group != [], do: sum.(:cost) * 1.0
    whole = Enum.sum_by(roots, &Map.get(session_cost, &1, 0.0))
    input = sum.(:input_tokens) + sum.(:cache_read_tokens) + sum.(:cache_creation_tokens)

    hooked_cost =
      group |> Enum.filter(&MapSet.member?(hooked, &1.root)) |> Enum.sum_by(&(&1.cost || 0.0))

    %{
      agent_type: type,
      sessions: length(roots),
      people: group |> Enum.map(& &1.person) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length(),
      requests: sum.(:requests),
      cost: cost,
      share: if(cost && whole > 0, do: cost / whole),
      tokens: input + sum.(:output_tokens),
      cache_read: if(input > 0, do: sum.(:cache_read_tokens) / input),
      runs: run_count,
      per_run: if(run_count > 0 and hooked_cost > 0, do: hooked_cost / run_count)
    }
  end

  @doc "The main sessions with a subagent request of `type`."
  def session_ids(filters, type) do
    "session_hour_models"
    |> Rollups.all(
      filters,
      "SELECT DISTINCT root FROM rows WHERE thread = 'subagent' AND agent_type = $9",
      [type]
    )
    |> Enum.map(& &1.root)
  end

  # The subagent requests of each type, main session and person, and the
  # whole spend of each main session with a subagent request.
  defp threads(filters) do
    rows =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        , a AS (
          SELECT agent_type, root, person, sum(requests) AS requests, sum(cost) AS cost,
            sum(input_tokens) AS input_tokens, sum(output_tokens) AS output_tokens,
            sum(cache_read_tokens) AS cache_read_tokens,
            sum(cache_creation_tokens) AS cache_creation_tokens
          FROM rows WHERE thread = 'subagent' GROUP BY 1, 2, 3
        )
        SELECT 'type' AS part, a.*, NULL::float8 AS whole FROM a
        UNION ALL
        SELECT 'session', NULL, root, NULL, NULL, NULL, NULL, NULL, NULL, NULL, sum(cost)
        FROM rows WHERE root IN (SELECT root FROM a) GROUP BY root
        """
      )

    {types, sessions} = Enum.split_with(rows, &(&1.part == "type"))
    %{types: types, sessions: Enum.map(sessions, &%{root: &1.root, cost: &1.whole})}
  end

  # The `SubagentStart` rows of the window inside the filters: the type
  # (of a request of the same subagent, else of the hook), the main session
  # and the subagent ID of each.
  defp runs(filters) do
    Repo.query!(
      """
      WITH s AS MATERIALIZED (
        SELECT DISTINCT session_id, data->>'agent_type' AS agent_type, data->>'agent_id' AS agent_id
        FROM events
        WHERE kind = 'subagent_start' AND time >= $1 AND time < $2 AND data ? 'agent_id'
          AND session_id IS NOT NULL
      ), f AS (#{SessionFacts.merged_sql("SELECT session_id FROM s")})
      SELECT coalesce(
          (SELECT r.data->>'agent_type' FROM events r
            WHERE r.kind = 'request' AND r.session_id = s.session_id
              AND r.data->>'agent_id' = s.agent_id AND r.data ? 'agent_type' LIMIT 1),
          s.agent_type),
        coalesce(f.root, s.session_id), s.agent_id
      FROM s JOIN f USING (session_id)
      WHERE ($3::text[] IS NULL OR lower(coalesce(f.otel_team, f.team)) = ANY($3))
        AND ($4::text IS NULL OR coalesce(f.otel_person, f.person) = $4)
        AND ($5::text IS NULL OR f.agent = $5)
      """,
      [filters.since, filters.until, Query.team_keys(filters), filters[:person], filters[:agent]]
    ).rows
    |> Enum.map(fn [type, root, id] -> %{agent_type: type, root: root, agent_id: id} end)
  end
end
