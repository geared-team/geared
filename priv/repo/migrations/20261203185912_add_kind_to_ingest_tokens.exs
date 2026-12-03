defmodule Geared.Repo.Migrations.AddKindToIngestTokens do
  use Ecto.Migration

  # The kind stays when the database clears user_id of a removed person, so
  # the admin page can name the token of a removed person.
  def up do
    alter table(:ingest_tokens) do
      add :kind, :string, null: false, default: "org"
    end

    execute "UPDATE ingest_tokens SET kind = 'team' WHERE team_id IS NOT NULL"
    execute "UPDATE ingest_tokens SET kind = 'person' WHERE user_id IS NOT NULL"
  end

  def down do
    alter table(:ingest_tokens) do
      remove :kind
    end
  end
end
