defmodule Geared.Repo.Migrations.CreateSessionContexts do
  use Ecto.Migration

  # The context sizes of each session, from the `geared_context` field of
  # turn ends and session ends (`Geared.Ingest.hook/3`). Each send has the
  # totals of the session so far, so the table keeps one row for each
  # session: the latest send. The MCP and skill pages look up the sessions of
  # a window here instead of in the turn end rows of the large events table.
  def change do
    create table(:session_contexts) do
      add :session_id, :text, null: false
      add :agent, :text
      add :time, :utc_datetime_usec, null: false
      add :mcp_servers, :map, null: false
      add :skills, :map, null: false
    end

    create unique_index(:session_contexts, [:session_id])
    create index(:session_contexts, [:time])
  end
end
