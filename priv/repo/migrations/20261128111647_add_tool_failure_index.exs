defmodule Geared.Repo.Migrations.AddToolFailureIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The error kinds of a tool (Geared.Analytics.ToolFailures) read the
  # failed tool results of a window. Failures are a few percent of the tool
  # results, so a partial index on them avoids a read of every tool result.
  def change do
    create index(:events, [:time],
             name: :events_tool_failure_index,
             where: "kind = 'tool_result' AND (data->>'success')::boolean = false",
             concurrently: true
           )
  end
end
