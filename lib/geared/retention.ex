defmodule Geared.Retention do
  @moduledoc """
  Deletes raw rows that are older than the retention setting. Without a
  setting, Geared keeps every row.

  Rules:

  - Raw rows are `events`, `metric_points`, `session_skills`,
    `session_contexts`, `session_devices` and `otlp_payloads`. An event, a metric point, a
    skill list or a context row is old when its `time` is before the limit. A payload is
    old when Geared received it before the limit and no row comes from it
    any more.
  - Geared keeps the links between sessions and pull requests (`pull_request`
    and `commit` events) at every age. The GitHub sync reads them to know
    which pull requests an agent made, and the `pull_requests` table is not
    raw data.
  - Rows go in batches of #{10_000}, so one delete does not lock a table for
    long.
  - Geared deletes nothing while the rollup backfill runs
    (`Geared.Rollups.backfilled?/0`), because the backfill builds the
    rollup rows from the raw rows, and a rollup row cannot come back after
    its raw rows are gone.
  - This process deletes once an hour. `config :geared, Geared.Retention,
    enabled: false` turns it off. The test configuration does that.
  """

  use GenServer
  import Ecto.Query
  require Logger

  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest.Payload
  alias Geared.Repo
  alias Geared.Retention.Setting

  @batch 10_000
  @kept_kinds ["pull_request", "commit"]

  def kept_kinds, do: @kept_kinds

  @doc "The retention setting, or a new one that keeps every row."
  def setting, do: Repo.one(from(s in Setting, limit: 1)) || %Setting{}

  @doc "The days that Geared keeps raw rows, or nil for every row."
  def raw_days, do: setting().raw_days

  def change_setting(%Setting{} = setting, attrs \\ %{}), do: Setting.changeset(setting, attrs)

  def save_setting(attrs), do: setting() |> Setting.changeset(attrs) |> Repo.insert_or_update()

  @doc """
  Deletes the raw rows that are older than the setting at `now`. Returns
  the number of deleted rows for each table, `:keep_all` without a
  setting, or `:backfill_running` while the rollup backfill runs.
  """
  def run(now) do
    cond do
      raw_days() == nil -> :keep_all
      not Geared.Rollups.backfilled?() -> :backfill_running
      true -> delete_before(DateTime.add(now, -raw_days() * 86_400))
    end
  end

  @doc "Deletes the raw rows that are older than `limit`, as in `run/1`."
  def delete_before(limit) do
    %{
      events:
        batches(
          from(e in Event,
            where: e.time < ^limit and (is_nil(e.kind) or e.kind not in @kept_kinds),
            select: e.id
          ),
          Event
        ),
      metric_points:
        batches(from(p in MetricPoint, where: p.time < ^limit, select: p.id), MetricPoint),
      session_devices:
        batches(
          from(d in "session_devices", where: d.time < ^limit, select: d.id),
          "session_devices"
        ),
      session_skills:
        batches(
          from(s in "session_skills", where: s.time < ^limit, select: s.id),
          "session_skills"
        ),
      session_contexts:
        batches(
          from(c in "session_contexts", where: c.time < ^limit, select: c.id),
          "session_contexts"
        ),
      otlp_payloads:
        batches(
          from(p in Payload,
            as: :p,
            where:
              p.inserted_at < ^limit and
                not exists(from(e in Event, where: e.payload_id == parent_as(:p).id, select: 1)) and
                not exists(
                  from(m in MetricPoint, where: m.payload_id == parent_as(:p).id, select: 1)
                ),
            select: p.id
          ),
          Payload
        )
    }
  end

  defp batches(ids, table, total \\ 0) do
    rows = from(t in table, where: t.id in subquery(limit(ids, @batch)))
    count = delete_batch(table, rows)

    if count < @batch, do: total + count, else: batches(ids, table, total + count)
  end

  # Preserve ownership in the same statement as deletion. NULL marks a
  # permanent conflict, including conflicts between separate batches.
  defp delete_batch(table, rows) when table in [Event, MetricPoint] do
    {delete, params} = Repo.to_sql(:delete_all, rows)

    sql = """
    WITH removed AS (
      #{delete} RETURNING session_id, attributes->>'user.email' AS email
    ), saved AS (
      INSERT INTO pruned_session_owners AS prior (session_id, email_digest)
      SELECT session_id, CASE WHEN min(email) = max(email) THEN sha256(convert_to(min(email), 'UTF8')) END
      FROM removed WHERE session_id IS NOT NULL AND email IS NOT NULL
      GROUP BY session_id ORDER BY session_id
      ON CONFLICT (session_id) DO UPDATE SET email_digest = NULL
      WHERE prior.email_digest IS NOT NULL AND prior.email_digest IS DISTINCT FROM excluded.email_digest
    )
    SELECT count(*) FROM removed
    """

    [[count]] = Repo.query!(sql, params).rows
    count
  end

  defp delete_batch(_, rows), do: elem(Repo.delete_all(rows), 0)

  def start_link(opts) do
    opts = Keyword.merge(Application.get_env(:geared, __MODULE__, []), opts)

    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts, name: __MODULE__),
      else: :ignore
  end

  @impl true
  def init(opts) do
    Process.send_after(self(), :tick, Keyword.get(opts, :first_run, :timer.minutes(1)))
    {:ok, Keyword.get(opts, :interval, :timer.hours(1))}
  end

  @impl true
  def handle_info(:tick, interval) do
    try do
      Geared.Tenant.each(fn ->
        with %{} = counts <-
               Geared.Operations.exclusive(__MODULE__, fn -> run(DateTime.utc_now()) end),
             do: Logger.info("Retention deleted #{inspect(counts)}")
      end)
    rescue
      e -> Logger.error("Geared.Retention.run failed: #{Exception.message(e)}")
    end

    Process.send_after(self(), :tick, interval)
    {:noreply, interval}
  end
end
