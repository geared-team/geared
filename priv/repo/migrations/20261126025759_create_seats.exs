defmodule Geared.Repo.Migrations.CreateSeats do
  use Ecto.Migration

  def change do
    # The paid seats of each agent, for the whole organization.
    create table(:seats) do
      add :agent, :text, null: false
      add :count, :integer, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:seats, [:agent])
  end
end
