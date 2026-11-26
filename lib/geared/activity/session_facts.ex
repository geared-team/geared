defmodule Geared.Activity.SessionFacts do
  @moduledoc """
  The facts of each session that pages read for all time: the agent, the
  team, the person and the first time. Pages read this table instead of
  every raw row of every session.

  `refresh/1` builds the facts from the raw rows of the given sessions, and
  `Geared.Activity.insert/3` calls it after each insert. The facts follow
  the rules of the raw queries that they replace:

  - `team` and `agent`: the largest value over the events and metric
    points of the session.
  - `otel_team` and `otel_person`: the largest value over the OpenTelemetry
    events, because hook rows can come without a team or a person.
  - `first_at`: the first event with a `kind`.
  - `headless`: an OpenTelemetry event says that the agent runs without its
    terminal UI (`Geared.Analytics.Modes`).

  The table only grows: a refresh adds a row when the facts of a session
  change, and `merged/0` combines the rows of each session by max and min.
  So two ingests of one session never wait for each other, and a refresh
  after retention deleted old raw rows keeps the facts of those rows. A
  session gets a new row only when it starts, or when a fact changes, for
  example when its first OpenTelemetry row comes after a hook row.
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
  end

  @doc "One row for each session: the stored rows combined by max and min."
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

  # Adds the facts of the sessions whose raw rows match `filter`, when they
  # change the stored facts.
  defp add(filter) do
    """
    INSERT INTO session_facts (session_id, agent, team, otel_team, otel_person, first_at, headless)
    SELECT n.session_id, greatest(n.agent, o.agent), greatest(n.team, o.team),
      greatest(n.otel_team, o.otel_team), greatest(n.otel_person, o.otel_person),
      least(n.first_at, o.first_at), greatest(n.headless, o.headless)
    FROM (
      SELECT session_id, max(agent) AS agent, max(team) AS team, max(otel_team) AS otel_team,
        max(otel_person) AS otel_person, min(first_at) AS first_at, bool_or(headless) AS headless
      FROM (
        SELECT session_id, agent, attributes->>'team.name' AS team,
          CASE WHEN source = 'otel' THEN attributes->>'team.name' END AS otel_team,
          CASE WHEN source = 'otel' THEN #{@person} END AS otel_person,
          CASE WHEN kind IS NOT NULL THEN time END AS first_at,
          CASE WHEN source = 'otel' THEN #{@headless} END AS headless
        FROM events WHERE session_id IS NOT NULL AND #{filter}
        UNION ALL
        SELECT session_id, agent, attributes->>'team.name', NULL, NULL, NULL, NULL
        FROM metric_points WHERE session_id IS NOT NULL AND #{filter}
      ) raw
      GROUP BY session_id
    ) n
    LEFT JOIN (
      SELECT session_id, max(agent) AS agent, max(team) AS team, max(otel_team) AS otel_team,
        max(otel_person) AS otel_person, min(first_at) AS first_at, bool_or(headless) AS headless
      FROM session_facts WHERE #{filter}
      GROUP BY session_id
    ) o ON o.session_id = n.session_id
    WHERE o.session_id IS NULL
      OR greatest(n.agent, o.agent) IS DISTINCT FROM o.agent
      OR greatest(n.team, o.team) IS DISTINCT FROM o.team
      OR greatest(n.otel_team, o.otel_team) IS DISTINCT FROM o.otel_team
      OR greatest(n.otel_person, o.otel_person) IS DISTINCT FROM o.otel_person
      OR least(n.first_at, o.first_at) IS DISTINCT FROM o.first_at
      OR greatest(n.headless, o.headless) IS DISTINCT FROM o.headless
    """
  end

  @doc "Adds the facts of the raw rows of `session_ids`."
  def refresh([]), do: :ok

  def refresh(session_ids) do
    Repo.query!(add("session_id = ANY($1)"), [Enum.uniq(session_ids)])
    :ok
  end

  @doc "Adds the facts of all raw rows."
  def rebuild, do: Repo.query!(add("true"), [], timeout: :infinity)
end
