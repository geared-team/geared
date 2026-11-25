defmodule Geared.Repo.Migrations.CreateTelemetryTables do
  use Ecto.Migration

  def change do
    create table(:otlp_payloads) do
      add :signal, :string, null: false
      add :body, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create table(:metric_points) do
      add :payload_id, references(:otlp_payloads, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :session_id, :string
      add :value, :float, null: false
      add :temporality, :integer
      add :start_time, :utc_datetime_usec
      add :time, :utc_datetime_usec, null: false
      add :attributes, :map, null: false
    end

    create index(:metric_points, [:name, :time])
    create index(:metric_points, [:session_id])
    create index(:metric_points, [:payload_id])

    create table(:events) do
      add :payload_id, references(:otlp_payloads, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :session_id, :string
      add :time, :utc_datetime_usec, null: false
      add :attributes, :map, null: false
    end

    create index(:events, [:name, :time])
    create index(:events, [:session_id])
    create index(:events, [:payload_id])
  end
end
