defmodule Geared.Operations.History do
  @moduledoc "Maintenance results without credentials, job arguments or error text."
  import Ecto.Query
  require Logger
  alias Geared.Operations.{Local, Storage}
  alias Geared.Repo

  def track(job, run) do
    start = System.monotonic_time(:millisecond)

    try do
      result = run.()
      save(job, start, outcome(result))
      result
    catch
      kind, reason ->
        save(job, start, "failed")
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp outcome({:error, _}), do: "failed"
  defp outcome(%{errors: [_ | _]}), do: "failed"
  defp outcome(%{errors: n}) when is_integer(n) and n > 0, do: "failed"
  defp outcome(%{failed: n}) when n > 0, do: "failed"

  defp outcome(result) when result in [:backfill_running, :keep_all, :busy, :no_token],
    do: "skipped"

  defp outcome(_), do: "ok"

  defp save(job, start, outcome) do
    now = DateTime.utc_now()

    row = %{
      job: job,
      outcome: outcome,
      finished_at: now,
      duration_ms: System.monotonic_time(:millisecond) - start
    }

    row =
      if job == "retention" do
        Repo.delete_all(
          from r in "maintenance_runs", where: r.finished_at < ^DateTime.add(now, -30, :day)
        )

        row =
          if Application.fetch_env!(:geared, :cloud),
            do: row,
            else: Map.put(row, :table_bytes, Storage.snapshot_bytes(now))

        disk =
          if is_nil(Geared.Tenant.id()), do: Local.disk(System.get_env("GEARED_DATA_DIR", "."))

        if is_map(disk), do: Map.merge(row, disk), else: row
      else
        row
      end

    Repo.insert_all("maintenance_runs", [row])
  rescue
    _ -> Logger.warning("Could not record the maintenance result.")
  end

  def recent(limit) do
    Repo.all(
      from r in "maintenance_runs",
        order_by: [desc: r.finished_at, desc: r.id],
        limit: ^limit,
        select: %{
          id: r.id,
          job: r.job,
          outcome: r.outcome,
          duration_ms: r.duration_ms,
          finished_at: type(r.finished_at, :utc_datetime_usec)
        }
    )
  end

  def latest do
    Repo.all(
      from r in "maintenance_runs",
        distinct: r.job,
        order_by: [desc: r.finished_at, desc: r.id],
        select: {r.job, r.outcome}
    )
  end

  def days_left(%{total_bytes: total, free_bytes: free}) do
    now = DateTime.utc_now()

    sample =
      Repo.one(
        from r in "maintenance_runs",
          where: r.total_bytes == ^total and r.finished_at >= ^DateTime.add(now, -7, :day),
          order_by: r.finished_at,
          limit: 1,
          select: {r.free_bytes, type(r.finished_at, :utc_datetime_usec)}
      )

    with {prior, time} when prior > free <- sample,
         seconds when seconds >= 86_400 <- DateTime.diff(now, time) do
      div(free * seconds, (prior - free) * 86_400)
    else
      _ -> nil
    end
  end

  def days_left(_), do: nil
end
