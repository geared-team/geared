defmodule Geared.Repo.Migrations.AddUserIngestTokens do
  use Ecto.Migration

  # Only DDL, so the locks on ingest_tokens and otlp_payloads end at once.
  # The backfill of the stamp is the next migration.
  def up do
    alter table(:ingest_tokens) do
      add :user_id, references(:users, on_delete: :nilify_all)
      add :last_used_at, :utc_datetime
    end

    create index(:ingest_tokens, [:user_id])

    create constraint(:ingest_tokens, :team_or_user, check: "team_id IS NULL OR user_id IS NULL")

    alter table(:otlp_payloads) do
      add :stamp, :map, null: false, default: %{}
    end
  end

  def down do
    alter table(:otlp_payloads) do
      remove :stamp
    end

    drop constraint(:ingest_tokens, :team_or_user)

    alter table(:ingest_tokens) do
      remove :user_id
      remove :last_used_at
    end
  end
end
