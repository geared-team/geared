defmodule Geared.Repo.Migrations.AddUserIngestTokens do
  use Ecto.Migration

  # `otlp_payloads.team` stays for now: the old machine writes it during a
  # deploy. The migration that drops it runs the backfill again first.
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

    execute "UPDATE otlp_payloads SET stamp = jsonb_build_object('team.name', team) WHERE team IS NOT NULL"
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
