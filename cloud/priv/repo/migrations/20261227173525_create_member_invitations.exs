defmodule Geared.Repo.Migrations.CreateMemberInvitations do
  use Ecto.Migration

  def change do
    create table(:member_invitations) do
      add :org_id, references(:organizations), null: false
      add :email, :citext, null: false
      add :role, :string, null: false
      add :sent_by, :citext, null: false
      add :token_hash, :binary, null: false
      add :expires_at, :utc_datetime, null: false
      add :accepted_at, :utc_datetime
      add :revoked_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:member_invitations, [:token_hash])

    create unique_index(:member_invitations, [:org_id, :email],
             where: "accepted_at IS NULL AND revoked_at IS NULL"
           )
  end
end
