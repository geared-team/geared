defmodule Geared.Repo.Migrations.CreateSessionFacts do
  use Ecto.Migration

  def up do
    # Rows are only added. Geared.Activity.SessionFacts.merged/0 combines
    # the rows of each session.
    create table(:session_facts, primary_key: false) do
      add :session_id, :text, null: false
      add :agent, :text
      add :team, :text
      add :otel_team, :text
      add :otel_person, :text
      add :first_at, :utc_datetime_usec
      add :headless, :boolean
    end

    create index(:session_facts, [:session_id])

    flush()
    Geared.Activity.SessionFacts.rebuild()
  end

  def down, do: drop(table(:session_facts))
end
