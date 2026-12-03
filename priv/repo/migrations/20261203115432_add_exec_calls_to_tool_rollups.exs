defmodule Geared.Repo.Migrations.AddExecCallsToToolRollups do
  use Ecto.Migration

  # `session_hour_tools` counts the MCP rows of Codex exec calls
  # (`Geared.Ingest.Hook`) in `exec_calls`, not in `size_calls`, because
  # these rows have no sizes. No stored row has such a row yet, so 0 is
  # right for each stored row, and the rollups need no new build.
  def change do
    alter table(:session_hour_tools) do
      add :exec_calls, :integer, null: false, default: 0
    end
  end
end
