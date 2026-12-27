defmodule Geared.Repo.Migrations.CreateCloudLoginTokens do
  use Ecto.Migration

  def change do
    create table(:cloud_login_tokens, primary_key: false) do
      add :token_hash, :binary, primary_key: true
      add :email, :citext, null: false
      add :expires_at, :utc_datetime, null: false
      add :session, :boolean, null: false
    end

    create index(:cloud_login_tokens, [:expires_at])
  end
end
