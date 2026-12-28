defmodule Geared.Operations.Storage do
  @moduledoc "Table space in the current PostgreSQL schema, including indexes and large values."
  import Ecto.Query
  alias Geared.{Repo, Retention}

  @timed ~w(events metric_points session_devices session_skills session_contexts)
  @sample_bytes 4_194_304

  @doc "Return the first table size for a UTC day. Call inside the exclusive retention task."
  def snapshot_bytes(now) do
    midnight = DateTime.new!(DateTime.to_date(now), ~T[00:00:00])

    unless Repo.exists?(
             from r in "maintenance_runs",
               where: r.finished_at >= ^midnight and not is_nil(r.table_bytes)
           ) do
      tables() |> Enum.sum_by(& &1.bytes)
    end
  end

  def report do
    tables = tables()
    total = Enum.sum_by(tables, & &1.bytes)
    now = DateTime.utc_now()

    groups =
      tables
      |> Enum.group_by(&group(&1.name))
      |> Enum.map(fn {name, rows} -> {name, Enum.sum_by(rows, & &1.bytes)} end)
      |> Enum.sort_by(&elem(&1, 1), :desc)

    %{
      total_bytes: total,
      groups: groups,
      growth: growth(total, now),
      retention: retention(tables, now)
    }
  end

  defp tables do
    Repo.all(
      from c in "pg_class",
        prefix: "pg_catalog",
        where:
          fragment(
            "? = current_schema()::regnamespace AND ? IN ('r', 'm')",
            c.relnamespace,
            c.relkind
          ),
        select: %{
          name: c.relname,
          bytes: fragment("pg_total_relation_size(?)", c.oid),
          heap: fragment("pg_relation_size(?)", c.oid)
        }
    )
  end

  defp group("otlp_payloads"), do: "Original payloads"
  defp group("events"), do: "Events"
  defp group("metric_points"), do: "Metrics"
  defp group(name) when name in @timed, do: "Raw session data"
  defp group("session_" <> _), do: "Session summaries"
  defp group("rollup_" <> _), do: "Session summaries"
  defp group("pull_request" <> _), do: "Delivery"

  defp group(name) when name in ~w(direct_deliveries deployments delivery_production),
    do: "Delivery"

  defp group(_), do: "Other tables"

  defp growth(total, now) do
    baseline =
      Repo.one(
        from r in "maintenance_runs",
          where:
            not is_nil(r.table_bytes) and r.finished_at >= ^DateTime.add(now, -30, :day) and
              r.finished_at <= ^DateTime.add(now, -1, :day),
          order_by: r.finished_at,
          limit: 1,
          select: {r.table_bytes, type(r.finished_at, :utc_datetime_usec)}
      )

    if baseline do
      {bytes, time} = baseline
      days = DateTime.diff(now, time) / 86_400
      daily = (total - bytes) / days

      %{
        since: time,
        daily_bytes: round(daily),
        projected_bytes: if(daily >= 0, do: round(total + daily * 30))
      }
    end
  end

  defp retention(tables, now) do
    days = Retention.raw_days()
    cutoff = DateTime.add(now, -(days || 32), :day)
    estimates = for t <- tables, t.name in @timed, do: estimate(t, cutoff)
    bytes = if Enum.all?(estimates, &is_integer/1), do: Enum.sum(estimates)
    %{days: days, bytes: bytes}
  end

  # Sample heap pages so that opening System health does not scan large tables.
  defp estimate(table, cutoff) do
    percent = min(100, 100 * @sample_bytes / max(table.heap, 1))
    hint = "TABLESAMPLE SYSTEM (#{percent})"

    eligible =
      if table.name == "events" do
        dynamic(
          [r],
          r.time < ^cutoff and (is_nil(r.kind) or r.kind not in ^Retention.kept_kinds())
        )
      else
        dynamic([r], r.time < ^cutoff)
      end

    rows = from r in table.name, hints: [unsafe_fragment(^hint)]
    sampled = select(rows, ^%{eligible: eligible})

    case Repo.one(from r in subquery(sampled), select: {count(), filter(count(), r.eligible)}) do
      {count, _} when percent < 100 and count < 100 -> nil
      {0, _} -> 0
      {count, old} -> round(table.bytes * old / count)
    end
  end
end
