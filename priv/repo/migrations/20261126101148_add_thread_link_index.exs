defmodule Geared.Repo.Migrations.AddThreadLinkIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # The hook rows that link a subagent thread with its own session ID to
  # its main session (`Geared.Analytics.Query.threads/1`).
  def change do
    create index(:events, [:time],
             name: :events_thread_link_index,
             where:
               "kind IN ('subagent_start', 'subagent_stop') AND (data->>'own_session') IS NOT NULL",
             concurrently: true
           )
  end
end
