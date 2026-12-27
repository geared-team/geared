defmodule Geared.Repo.Migrations.CreateCloudOperators do
  use Ecto.Migration

  def change do
    create table(:cloud_operators) do
      add :email, :citext, null: false
      add :user_id, references(:users, on_delete: :nilify_all)
      add :permission, :text, null: false
      add :granted_by, :text, null: false
      add :activated_at, :utc_datetime
      add :revoked_by, :text
      add :revoked_at, :utc_datetime
      timestamps(type: :utc_datetime, updated_at: false)
    end

    create unique_index(:cloud_operators, [:email], where: "revoked_at IS NULL")
    create unique_index(:cloud_operators, [:user_id], where: "revoked_at IS NULL")

    create constraint(:cloud_operators, :valid_permission,
             check: "permission IN ('manager', 'reviewer')"
           )
  end
end
