defmodule Geared.Repo.Migrations.AddToolResultCallIdIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The permission report finds the tool result of each decision by its
  # call ID. Postgres ignores the statistics of a partial index, so without
  # the statistics object it expects thousands of rows for one call ID and
  # does not use the index.
  def up do
    create index(:events, ["(data->>'call_id')"],
             name: :events_tool_result_call_id_index,
             where: "kind = 'tool_result'",
             concurrently: true
           )

    execute("CREATE STATISTICS events_call_id_stats ON ((data->>'call_id')) FROM events")
    execute("ANALYZE events")
  end

  def down do
    execute("DROP STATISTICS events_call_id_stats")
    drop index(:events, [], name: :events_tool_result_call_id_index, concurrently: true)
  end
end
