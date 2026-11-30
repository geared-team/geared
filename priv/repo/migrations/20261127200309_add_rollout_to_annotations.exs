defmodule Geared.Repo.Migrations.AddRolloutToAnnotations do
  use Ecto.Migration

  def change do
    alter table(:annotations) do
      add :rollout_kind, :string
      add :rollout_name, :string
      add :rollout_command, :string
    end
  end
end
