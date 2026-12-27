defmodule Geared.Repo.Migrations.CreateCloudDeviceGrants do
  use Ecto.Migration

  def change do
    create table(:cloud_device_grants) do
      add :device_hash, :binary, null: false
      add :user_hash, :binary, null: false
      add :expires_at, :utc_datetime, null: false
      add :membership_id, references(:memberships, on_delete: :delete_all)
    end

    create unique_index(:cloud_device_grants, [:device_hash])
    create unique_index(:cloud_device_grants, [:user_hash])
    create index(:cloud_device_grants, [:expires_at])
  end
end
