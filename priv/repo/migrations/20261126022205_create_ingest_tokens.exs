defmodule Geared.Repo.Migrations.CreateIngestTokens do
  use Ecto.Migration

  def change do
    # A revoked token stays, so a server that ever had a token keeps
    # requiring one.
    create table(:ingest_tokens) do
      add :team_id, references(:teams, on_delete: :restrict), null: false
      add :name, :string, null: false
      add :token_hash, :binary, null: false
      add :revoked_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create unique_index(:ingest_tokens, [:token_hash])
    create index(:ingest_tokens, [:team_id])

    # The team of the token that sent a payload, so a later derive keeps it.
    alter table(:otlp_payloads) do
      add :team, :string
    end
  end
end
