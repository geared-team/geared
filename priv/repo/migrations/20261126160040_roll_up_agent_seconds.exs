defmodule Geared.Repo.Migrations.RollUpAgentSeconds do
  use Ecto.Migration

  # The OpenTelemetry agent seconds of each session hour and day
  # (`m_agent_seconds`), next to the keyboard seconds. Every session hour
  # with a metric point already has a `session_hours` row, so the update
  # fills the stored rows exactly, with the rule of the builder in
  # Geared.Rollups (delta points only). Codex points carry no session ID, so
  # they are in no rollup.
  def up do
    alter table(:session_hours) do
      add :m_agent_seconds, :float, null: false, default: 0.0
    end

    alter table(:session_days) do
      add :m_agent_seconds, :float, null: false, default: 0.0
    end

    execute """
    UPDATE session_hours h SET m_agent_seconds = p.seconds
    FROM (
      SELECT session_id, date_trunc('hour', time) AS hour, sum(value) AS seconds
      FROM metric_points
      WHERE measure = 'agent_seconds' AND temporality = 1 AND session_id IS NOT NULL
      GROUP BY 1, 2
    ) p
    WHERE h.session_id = p.session_id AND h.hour = p.hour
    """

    execute """
    UPDATE session_days d SET m_agent_seconds = h.seconds
    FROM (
      SELECT session_id, interactive, committed, delivered, hour::date AS day,
        sum(m_agent_seconds) AS seconds
      FROM session_hours WHERE m_agent_seconds > 0
      GROUP BY 1, 2, 3, 4, 5
    ) h
    WHERE d.session_id = h.session_id AND d.day = h.day AND d.interactive = h.interactive
      AND d.committed = h.committed AND d.delivered = h.delivered
    """
  end

  def down do
    alter table(:session_hours) do
      remove :m_agent_seconds
    end

    alter table(:session_days) do
      remove :m_agent_seconds
    end
  end
end
