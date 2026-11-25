defmodule Geared.Repo.Migrations.NormalizeAgents do
  use Ecto.Migration

  def change do
    alter table(:metric_points) do
      add :agent, :string
      add :measure, :string
      add :instrument, :string, null: false, default: "sum"
      add :count, :float
      add :source, :string, null: false, default: "otel"
      modify :payload_id, :bigint, null: true, from: {:bigint, null: false}
    end

    alter table(:events) do
      add :agent, :string
      add :kind, :string
      add :data, :map, null: false, default: %{}
      add :source, :string, null: false, default: "otel"
      add :source_key, :string
      modify :payload_id, :bigint, null: true, from: {:bigint, null: false}
    end

    create index(:metric_points, [:measure, :time])
    create index(:events, [:kind, :time])
    create unique_index(:events, [:source_key])
  end
end
