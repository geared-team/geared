defmodule Geared.Repo.Migrations.CreateInstanceSettings do
  use Ecto.Migration

  def change do
    create table(:instance_settings, primary_key: false) do
      add :id, :integer, primary_key: true
      add :name, :string
      add :base_url, :string
      add :ingest_url, :string
      add :timezone, :string
      timestamps(type: :utc_datetime)
    end

    create constraint(:instance_settings, :one_instance, check: "id = 1")

    create table(:instance_audit) do
      add :actor_id, references(:users, on_delete: :nilify_all)
      add :action, :string, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end
end
