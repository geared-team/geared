defmodule Geared.Repo.Migrations.CreateRetentionSettings do
  use Ecto.Migration

  def change do
    # At most one row. Without a row, or with raw_days NULL, Geared keeps
    # every raw row.
    create table(:retention_settings) do
      add :raw_days, :integer
      timestamps(type: :utc_datetime)
    end
  end
end
