defmodule Geared.Repo.Migrations.CreateConfigGroups do
  use Ecto.Migration

  # A named set of configuration fingerprints, for example "with the
  # security MCP". An admin names the groups on /configs.
  def change do
    create table(:config_groups) do
      add :name, :text, null: false
      add :fingerprints, {:array, :text}, null: false, default: []
      timestamps(type: :utc_datetime)
    end

    create unique_index(:config_groups, [:name])
  end
end
