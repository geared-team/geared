defmodule Geared.Repo.Migrations.PreserveSessionOwnershipOnRetention do
  use Ecto.Migration

  def change do
    create table(:pruned_session_owners, primary_key: false) do
      add :session_id, :text, primary_key: true
      add :email_digest, :binary
    end
  end
end
