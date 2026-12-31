defmodule Geared.Activity.SessionFacts do
  @moduledoc """
  The facts of each session that pages read for all time. Pages and the
  rollup builders (`Geared.Rollups`) read this table instead of every raw
  row of every session.

  `Geared.Activity.insert/2` adds facts from new rows. Backfills use
  `refresh/1` to read the full session history. The facts:

  - `team` and `agent`: the largest value over the events and metric
    points of the session.
  - `otel_team` and `otel_person`: the largest value over the OpenTelemetry
    events, because hook rows can come without a team or a person.
  - `person`: the largest person over all events, also hook rows (Cursor
    sends `user.email` in its hooks).
  - `plan`: the subscription plan that Claude Code sends as
    `anthropic.plan`, such as `max`. Nil for a session that sends no plan:
    other agents, and Claude Code sessions without one.
  - `first_at`: the first event with a `kind` that is not a signal
    (`Geared.Activity.Event.signals/0`).
  - `headless`: an OpenTelemetry event says that the agent runs without its
    terminal UI, or a Cursor hook says that it is a background agent
    (`is_background_agent`, `Geared.Analytics.Modes`).
  - `acted`: a person acted in the session: a permission prompt answered by
    hand, or keyboard time (`Geared.Analytics.Modes`).
  - `hooked`: the hook sent the size of a tool call.
  - `committed`: the hook sent a commit. `delivered`: a commit or a pull
    request link.
  - `root` and `thread_type`: for a Codex subagent thread with its own
    session ID, the main session and the role. A subagent belongs to the
    session of its main thread. Claude Code sends the rows of a subagent
    with the session ID of the main thread, so it has no thread here. Codex
    sends the OpenTelemetry rows of a subagent thread with the thread ID as
    the session ID, and no link to the main thread. Its `SubagentStart` and
    `SubagentStop` hooks send the session of the main thread, the thread ID
    as `agent_id` and the role as `agent_type`. The hook marks these rows
    with `own_session`, so they give the link. A thread is a session of its
    own until its first such row.

  The table only grows: a refresh adds a row when the facts of a session
  change, and `merged/0` combines the rows of each session by max, min and
  or. So two ingests of one session never wait for each other, and a
  refresh after retention deleted old raw rows keeps the facts of those
  rows.
  """

  use Ecto.Schema
  import Ecto.Query
  alias Geared.Repo

  @primary_key false
  schema "session_facts" do
    field :session_id, :string
    field :agent, :string
    field :team, :string
    field :otel_team, :string
    field :otel_person, :string
    field :first_at, :utc_datetime_usec
    field :headless, :boolean
    field :person, :string
    field :plan, :string
    field :root, :string
    field :thread_type, :string
    field :acted, :boolean
    field :hooked, :boolean
    field :committed, :boolean
    field :delivered, :boolean
  end

  @doc "One row for each session: the stored rows combined by max, min and or."
  def merged do
    from(f in __MODULE__,
      group_by: f.session_id,
      select: %{
        session_id: f.session_id,
        agent: max(f.agent),
        team: max(f.team),
        otel_team: max(f.otel_team),
        otel_person: max(f.otel_person),
        first_at: min(f.first_at),
        headless: fragment("bool_or(?)", f.headless)
      }
    )
  end

  @headless "(attributes->>'query_source' = 'sdk' OR attributes->>'originator' = 'codex_exec' OR attributes->>'service.name' = 'codex_exec')"
  @person "coalesce(attributes->>'user.email', attributes->>'user.account_id', attributes->>'user.id')"
  @facts ~w(agent team otel_team otel_person first_at headless person root thread_type acted hooked committed delivered plan)
  @flags ~w(headless acted hooked committed delivered)

  defp aggregate_columns do
    Enum.map_join(@facts, ", ", &"#{combine(&1)}(#{&1}) AS #{&1}")
  end

  defp combine("first_at"), do: "min"
  defp combine(f) when f in @flags, do: "bool_or"
  defp combine(_f), do: "max"

  defp merge("first_at", a, b), do: "least(#{a}, #{b})"
  defp merge(_f, a, b), do: "greatest(#{a}, #{b})"

  @doc """
  SQL for the merged facts of the sessions in a subquery `ids`, one row
  for each session. The rollup builders join it.
  """
  def merged_sql(ids) do
    """
    SELECT session_id, #{aggregate_columns()}
    FROM session_facts WHERE session_id IN (#{ids})
    GROUP BY session_id
    """
  end

  # Adds the facts of the sessions whose raw rows match `filter`, when they
  # change the stored facts.
  defp add(events, metrics) do
    merged = fn f -> merge(f, "n.#{f}", "o.#{f}") end

    """
    WITH n AS (
      SELECT session_id, #{aggregate_columns()}
      FROM (
        SELECT session_id, agent, attributes->>'team.name' AS team,
          CASE WHEN source = 'otel' THEN attributes->>'team.name' END AS otel_team,
          CASE WHEN source = 'otel' THEN #{@person} END AS otel_person,
          CASE WHEN kind NOT IN (#{signals()}) THEN time END AS first_at,
          CASE WHEN source = 'otel' THEN #{@headless} ELSE (data->>'is_background_agent')::boolean END AS headless,
          #{@person} AS person, NULL AS root, NULL AS thread_type,
          source = 'otel' AND kind = 'tool_decision' AND data->>'decided_by' = 'user' AS acted,
          kind = 'tool_size' AS hooked, kind = 'commit' AS committed,
          kind IN ('commit', 'pull_request') AS delivered,
          CASE WHEN source = 'otel' THEN attributes->>'anthropic.plan' END AS plan
        FROM events WHERE session_id IS NOT NULL AND #{events}
        UNION ALL
        SELECT data->>'agent_id', NULL, NULL, NULL, NULL, NULL, NULL, NULL, session_id,
          data->>'agent_type', NULL, NULL, NULL, NULL, NULL
        FROM events
        WHERE kind IN ('subagent_start', 'subagent_stop') AND data->>'own_session' IS NOT NULL
          AND data->>'agent_id' IS NOT NULL AND session_id IS NOT NULL AND #{events}
        UNION ALL
        SELECT session_id, agent, attributes->>'team.name', NULL, NULL, NULL, NULL, NULL, NULL,
          NULL, measure = 'human_seconds' AND value > 0, NULL, NULL, NULL, NULL
        FROM metric_points WHERE session_id IS NOT NULL AND #{metrics}
      ) raw
      GROUP BY session_id
    ), o AS (#{merged_sql("SELECT session_id FROM n")})
    INSERT INTO session_facts (session_id, #{Enum.join(@facts, ", ")})
    SELECT n.session_id, #{Enum.map_join(@facts, ", ", merged)}
    FROM n LEFT JOIN o ON o.session_id = n.session_id
    WHERE o.session_id IS NULL
      OR #{Enum.map_join(@facts, "\n  OR ", &"#{merged.(&1)} IS DISTINCT FROM o.#{&1}")}
    """
  end

  defp signals,
    do: Enum.map_join(Geared.Activity.Event.signals(), ", ", &"'#{&1}'")

  @doc "Merge inserted facts and return the IDs whose history needs a full refresh."
  def add_inserted(schema, ids) do
    sql =
      case schema do
        Geared.Activity.Event -> add("id = ANY($1)", "false")
        Geared.Activity.MetricPoint -> add("false", "id = ANY($1)")
      end

    Repo.query!(sql <> " RETURNING session_id", [ids]).rows |> List.flatten()
  end

  @doc "Adds the facts of the raw rows of `session_ids`."
  def refresh([]), do: :ok

  def refresh(session_ids) do
    filter = "session_id = ANY($1)"
    Repo.query!(add(filter, filter), [Enum.uniq(session_ids)])
    :ok
  end

  @doc "Adds the facts of all raw rows."
  def rebuild, do: Repo.query!(add("true", "true"), [], timeout: :infinity)
end
