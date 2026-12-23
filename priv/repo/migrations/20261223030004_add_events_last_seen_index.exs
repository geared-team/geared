defmodule Geared.Repo.Migrations.AddEventsLastSeenIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def change do
    create index(:events, [:agent, :source, :time],
             where: "agent IS NOT NULL",
             concurrently: true
           )
  end
end
