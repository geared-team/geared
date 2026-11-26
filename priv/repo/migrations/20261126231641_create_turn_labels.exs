defmodule Geared.Repo.Migrations.CreateTurnLabels do
  use Ecto.Migration

  # The class that a person gives to one of their own turns, with the class
  # of the rules and the version of the rules at that time. A turn is its
  # session and its start, as in session_turns. No foreign key: the rollup
  # job deletes and inserts the turn rows again.
  def change do
    create table(:turn_labels) do
      add :session_id, :text, null: false
      add :started_at, :naive_datetime_usec, null: false
      add :person, :text, null: false
      add :label, :text, null: false
      add :rule_class, :text, null: false
      add :version, :integer, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:turn_labels, [:session_id, :started_at])
    create index(:turn_labels, [:person])
  end
end
