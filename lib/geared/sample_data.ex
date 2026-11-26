defmodule Geared.SampleData do
  @moduledoc """
  The synthetic data of `priv/repo/demo_seeds.exs` on a new instance, so a
  person sees full pages before their own agent sends anything.

  Rules:

  - `load/0` runs the seed only while the data tables are empty. It locks
    them first, so no other row can arrive during the load, and every row
    in them at the end comes from the seed. It keeps the keys of those rows
    in one `sample_data` row. A failed load leaves nothing.
  - `remove/0` deletes the rows of these keys, and keeps the rows that
    arrived after the load. A table with a `session_id` column loses the
    rows of the sample sessions, also the rollup rows that the rollup job
    built after the load. The other tables lose the rows with the kept IDs.
    A seat stays when an admin changed its count after the load.
  - The seed writes into the tables below and into tables with a
    `session_id` column. A new table of the seed with neither must go into
    `@id_tables`, or the removal test fails.
  """

  import Ecto.Query
  alias Geared.Repo

  @seed "priv/repo/demo_seeds.exs"
  @id_tables ~w(otlp_payloads pull_requests pull_request_survival deployments delivery_production annotations)

  @doc "Whether the sample data is loaded."
  def loaded?, do: Repo.exists?(from(s in "sample_data"))

  @doc "The IDs of the sample sessions. Empty when the sample data is not loaded."
  def session_ids, do: Repo.all(from(s in "sample_data", select: s.session_ids)) |> List.flatten()

  @doc """
  Loads the sample data. Returns `:ok`, or `{:error, :not_empty}` when a
  data table has rows.
  """
  def load do
    Repo.transaction(
      fn ->
        tables = lock_tables()
        if Enum.any?(tables, &rows?/1), do: Repo.rollback(:not_empty)

        Code.eval_file(Application.app_dir(:geared, @seed))

        Repo.insert_all("sample_data", [
          %{
            session_ids: written_sessions(),
            row_ids: Map.new(@id_tables, &{&1, ids(&1)}),
            seats: Map.new(Repo.all(from(s in "seats", select: {s.agent, s.count}))),
            inserted_at: DateTime.utc_now(:second)
          }
        ])
      end,
      timeout: :infinity
    )
    |> done()
  end

  @doc "Removes the sample data. Rows that arrived after the load stay."
  def remove do
    Repo.transaction(
      fn ->
        lock_tables()

        for marker <-
              Repo.all(
                from(s in "sample_data", select: map(s, [:id, :session_ids, :row_ids, :seats]))
              ) do
          for table <- session_tables() do
            Repo.delete_all(from(t in table, where: t.session_id in ^marker.session_ids))
          end

          for {table, ids} <- marker.row_ids do
            Repo.delete_all(from(t in table, where: t.id in ^ids))
          end

          for {agent, count} <- marker.seats do
            Repo.delete_all(from(s in "seats", where: s.agent == ^agent and s.count == ^count))
          end

          Repo.delete_all(from(s in "sample_data", where: s.id == ^marker.id))
        end
      end,
      timeout: :infinity
    )
    |> done()
  end

  # The seed broadcasts inside the transaction, before its rows are
  # visible, so the open pages load again after the commit.
  defp done({:ok, _}) do
    Geared.Activity.broadcast("sample")
    :ok
  end

  defp done({:error, reason}), do: {:error, reason}

  # SHARE ROW EXCLUSIVE lets other sessions read, and makes their writes
  # wait until the transaction ends.
  defp lock_tables do
    tables = Enum.uniq(session_tables() ++ @id_tables ++ ["seats"])
    Repo.query!("LOCK TABLE #{Enum.join(tables, ", ")} IN SHARE ROW EXCLUSIVE MODE")
    tables
  end

  defp session_tables do
    Repo.query!("""
    SELECT c.relname FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = current_schema() AND c.relkind IN ('r', 'p') AND NOT c.relispartition
      AND a.attname = 'session_id' AND NOT a.attisdropped
    ORDER BY c.relname
    """).rows
    |> List.flatten()
  end

  defp rows?(table), do: Repo.exists?(from(t in table))

  defp written_sessions do
    session_tables()
    |> Enum.map_join(
      " UNION ",
      &"SELECT session_id::text FROM #{&1} WHERE session_id IS NOT NULL"
    )
    |> Repo.query!()
    |> Map.fetch!(:rows)
    |> List.flatten()
  end

  defp ids(table), do: Repo.all(from(t in table, select: t.id))
end
