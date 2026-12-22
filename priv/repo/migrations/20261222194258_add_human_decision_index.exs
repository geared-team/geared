defmodule Geared.Repo.Migrations.AddHumanDecisionIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:events, [:session_id, :time],
             name: :events_human_decision_index,
             where: "kind = 'tool_decision' AND data->>'decided_by' = 'user'",
             concurrently: true
           )
  end
end
