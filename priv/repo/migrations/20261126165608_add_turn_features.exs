defmodule Geared.Repo.Migrations.AddTurnFeatures do
  use Ecto.Migration

  # The features of each turn that the turn classes read
  # (`Geared.Analytics.TurnClasses`): the features of the prompt, the
  # events inside the turn, and the end of the turn before it. NULL means
  # that the rows do not say. The rollup job builds all stored rows again
  # from `backfill_before` (docs/rollups.md, section 9). Until then, the
  # pages read the older turns from raw rows.
  def up do
    alter table(:session_turns) do
      add :origin, :text
      add :permission_mode, :text
      add :command_name, :text
      add :command_source, :text
      add :own_length, :text
      add :paste_ratio, :text
      add :paste_estimated, :boolean
      add :structure, {:array, :text}
      add :ack, :text
      add :agent_prompts, :integer, null: false, default: 0
      add :end_status, :text
      add :ended_with_question, :boolean
      add :approvals, :integer, null: false, default: 0
      add :rejections, :integer, null: false, default: 0
      add :plan_approvals, :integer, null: false, default: 0
      add :plan_rejections, :integer, null: false, default: 0
      add :interrupts, :integer, null: false, default: 0
      add :permission_waits, :integer, null: false, default: 0
      add :crons, :integer
      add :previous_status, :text
      add :after_question, :boolean
      add :after_rejection, :boolean
      add :after_plan, :boolean
      add :after_crons, :boolean
      add :gap, :float
    end

    rebuild()
  end

  def down do
    alter table(:session_turns) do
      for column <-
            ~w(origin permission_mode command_name command_source own_length paste_ratio paste_estimated structure ack agent_prompts end_status ended_with_question approvals rejections plan_approvals plan_rejections interrupts permission_waits crons previous_status after_question after_rejection after_plan after_crons gap)a,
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
