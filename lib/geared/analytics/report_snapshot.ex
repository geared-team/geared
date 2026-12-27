defmodule Geared.Analytics.ReportSnapshot do
  @moduledoc "Keeps the queries of a report on one PostgreSQL snapshot."
  import Ecto.Query
  alias Geared.Repo

  def read(fun, opts \\ []) do
    Repo.transact(
      fn ->
        unless sandbox?(),
          do: Repo.query!("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY")

        if opts[:limit_statement_time], do: Repo.query!("SET LOCAL statement_timeout = '45s'")
        fun.()
      end,
      timeout: :timer.minutes(2)
    )
  end

  def revision do
    if sandbox?() do
      # Sandbox writes do not advance the outer transaction's snapshot.
      Repo.one!(
        from t in "pg_stat_xact_user_tables",
          select: {fragment("txid_current()"), sum(t.n_tup_ins + t.n_tup_upd + t.n_tup_del)}
      )
    else
      Repo.query!("SELECT pg_current_snapshot()::text").rows
    end
  end

  defp sandbox?, do: Repo.config()[:pool] == Ecto.Adapters.SQL.Sandbox
end
