defmodule Geared.Repo.Migrations.RemoveSampleData do
  use Ecto.Migration

  # Geared no longer loads sample data. An instance that loaded it and did
  # not remove it still has the rows, with their keys in the `sample_data`
  # table. This migration deletes those rows, as the removed
  # Geared.SampleData.remove/0 did, and then drops the table:
  #
  # - in each table with a `session_id` column, the rows of the sample
  #   sessions, also the rollup rows built after the load;
  # - in the tables of `row_ids`, the rows with the kept IDs;
  # - a seat whose count is still the count of the load.
  #
  # Rows that arrived after the load stay. Without a `sample_data` row, it
  # deletes nothing.

  @id_tables ~w(otlp_payloads pull_requests pull_request_survival deployments delivery_production annotations)

  def up do
    delete_sample_rows(repo())
    drop_if_exists table(:sample_data)
  end

  def down do
    create table(:sample_data) do
      add :session_ids, {:array, :text}, null: false
      add :row_ids, :map, null: false
      add :seats, :map, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end

  @doc "Deletes the rows that the `sample_data` table marks. Returns the count of deleted rows."
  def delete_sample_rows(repo) do
    if repo.query!("SELECT to_regclass('sample_data')").rows == [[nil]] do
      0
    else
      %{rows: markers} = repo.query!("SELECT session_ids, row_ids, seats FROM sample_data")
      Enum.sum_by(markers, &delete_marker(repo, &1))
    end
  end

  defp delete_marker(repo, [session_ids, row_ids, seats]) do
    sessions =
      for table <- session_tables(repo) do
        repo.query!("DELETE FROM #{table} WHERE session_id::text = ANY($1)", [session_ids]).num_rows
      end

    ids =
      for {table, ids} <- row_ids, table in @id_tables, exists?(repo, table) do
        repo.query!("DELETE FROM #{table} WHERE id = ANY($1)", [ids]).num_rows
      end

    seats =
      for {agent, count} <- seats do
        repo.query!("DELETE FROM seats WHERE agent = $1 AND count = $2", [agent, count]).num_rows
      end

    Enum.sum(sessions ++ ids ++ seats)
  end

  defp session_tables(repo) do
    repo.query!("""
    SELECT c.relname FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = current_schema() AND c.relkind IN ('r', 'p') AND NOT c.relispartition
      AND a.attname = 'session_id' AND NOT a.attisdropped
    ORDER BY c.relname
    """).rows
    |> List.flatten()
  end

  defp exists?(repo, table),
    do: repo.query!("SELECT to_regclass($1::text)", [table]).rows != [[nil]]
end
