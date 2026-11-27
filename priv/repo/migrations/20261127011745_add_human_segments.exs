defmodule Geared.Repo.Migrations.AddHumanSegments do
  use Ecto.Migration

  # The facts of the human segments of each turn (`Geared.Analytics.Timing`):
  # whether an agent started the prompt, the first and last human action,
  # the action that answers the wait, and the Claude Code `idle_prompt`
  # flag. `human_end` becomes the reach of a turn at the largest threshold
  # of the band. The rollup job builds all stored rows again from
  # `backfill_before` (docs/rollups.md, section 9). Until then, the pages
  # read the older turns from raw rows.
  def up do
    alter table(:session_turns) do
      add :agent_started, :boolean, null: false, default: false
      add :first_action, :utc_datetime_usec
      add :last_action, :utc_datetime_usec
      add :answer_at, :utc_datetime_usec
      add :idle_prompt, :boolean
    end

    rebuild()
  end

  def down do
    alter table(:session_turns) do
      for column <- ~w(agent_started first_action last_action answer_at idle_prompt)a,
          do: remove(column)
    end

    rebuild()
  end

  defp rebuild do
    execute """
    UPDATE rollup_state SET backfill_before = date_trunc('hour', now() AT TIME ZONE 'UTC') + interval '1 hour'
    WHERE id = 1 AND (EXISTS (SELECT 1 FROM events) OR EXISTS (SELECT 1 FROM metric_points))
    """
  end
end
