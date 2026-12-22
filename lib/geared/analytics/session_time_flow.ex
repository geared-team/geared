defmodule Geared.Analytics.SessionTimeFlow do
  @moduledoc "Elapsed time by session, next recorded event and delivery outcome."

  alias Geared.Analytics.{Timing, TurnClasses}
  alias Geared.Rollups

  def rows(%{person: person} = filters) when is_binary(person) and person != "" do
    features = Enum.map_join(TurnClasses.features(), ", ", &"'#{&1}', #{&1}")
    later = %{filters | until: DateTime.add(filters.until, Timing.away() + 1)}

    # The turn boundaries prevent an event from taking time outside its turn.
    Rollups.all(
      "session_turns",
      later,
      """
      , turns AS (
        SELECT session_id, root, interactive, started_at, ended_at, #{Timing.wait_end()} AS answer,
          lead(started_at) OVER w AS next_start,
          lead(jsonb_build_object(#{features})) OVER w AS features
        FROM rows WINDOW w AS (PARTITION BY session_id ORDER BY started_at)
      ), active AS (
        SELECT * FROM turns WHERE started_at < $9 AND ended_at > $1 AND ended_at > started_at
      ), marks AS (
        SELECT session_id, greatest(started_at, $1) AS at_time, 2 AS edge, 'start' AS step FROM active
        UNION ALL
        SELECT session_id, least(ended_at, $9), 1, 'After last event' FROM active
        UNION ALL
        SELECT e.session_id, e.time, 0,
          CASE
            WHEN e.kind = 'tool_decision' THEN 'Manual decision'
            WHEN e.kind = 'request' AND e.data->>'agent_id' IS NOT NULL THEN 'Subagents'
            WHEN e.kind = 'request' THEN 'Model response'
            WHEN e.data->>'tool' IN ('Read','Grep','Glob','LS') THEN 'Read or search'
            WHEN e.data->>'tool' IN ('Edit','Write','MultiEdit','NotebookEdit','apply_patch') THEN 'Edit files'
            WHEN e.data->>'tool' = 'Bash' THEN 'Shell'
            WHEN e.data->>'tool' IN ('WebFetch','WebSearch') THEN 'Web'
            ELSE 'Other tools'
          END
        FROM events e WHERE e.session_id IN (SELECT session_id FROM active)
          AND e.time > $1 AND e.time <= $9
          AND (e.kind IN ('request','tool_result') OR (e.kind = 'tool_decision' AND e.data->>'decided_by' = 'user'))
      ), intervals AS (
        SELECT *, lag(at_time) OVER w AS previous, sum(CASE edge WHEN 2 THEN 1 WHEN 1 THEN -1 ELSE 0 END)
          OVER (w ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS depth
        FROM marks WINDOW w AS (PARTITION BY session_id ORDER BY at_time, edge, step)
      ), parts AS (
        SELECT session_id, step, at_time, at_time - previous AS elapsed, NULL::jsonb AS features
        FROM intervals WHERE depth > 0 AND edge <> 2 AND at_time > previous
        UNION ALL
        SELECT session_id, 'wait', answer, least(answer, $9) - greatest(ended_at, $1),
          CASE WHEN next_start = answer THEN features END
        FROM turns WHERE interactive AND answer IS NOT NULL AND least(answer, $9) > greatest(ended_at, $1)
      ), merged AS (
        SELECT DISTINCT e.session_id FROM events e
        JOIN pull_requests pr ON pr.url = e.data->>'url' AND pr.state = 'merged'
        WHERE e.kind = 'pull_request' AND e.session_id IN (SELECT root FROM turns)
      )
      SELECT p.session_id, p.step, p.features, m.session_id IS NOT NULL AS merged,
        max(p.at_time) AS event_at, sum(extract(epoch FROM p.elapsed))::float8 AS amount
      FROM parts p JOIN (SELECT DISTINCT session_id, root FROM turns) t USING (session_id)
      LEFT JOIN merged m ON m.session_id = t.root
      GROUP BY 1, 2, 3, 4
      """,
      [filters.until]
    )
    |> Enum.map(&classify/1)
  end

  defp classify(%{step: "wait"} = row) do
    turn =
      Map.new(TurnClasses.features(), &{&1, row.features && row.features[Atom.to_string(&1)]})

    step =
      case row.features && TurnClasses.group(TurnClasses.classify(turn)) do
        "steering" -> "Before direction"
        "relay" -> "Before retry or continue"
        _ -> "Other wait"
      end

    %{row | step: step, features: nil} |> Map.put(:state, "Waiting for person")
  end

  defp classify(row) do
    Map.put(
      row,
      :state,
      if(row.step == "Manual decision", do: "Awaiting decision", else: "In a turn")
    )
  end
end
