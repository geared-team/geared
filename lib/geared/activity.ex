defmodule Geared.Activity do
  @moduledoc """
  The normalized record of what coding agents did: events and metric points
  with a common `agent`, `kind` and `measure` for every agent.

  OpenTelemetry and agent hooks write here through `Geared.Ingest`, and the
  GitHub sync adds pull request links through `Geared.Outcomes`.
  `Geared.Analytics` reads from here.
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.{Event, SessionFacts}

  @topic "telemetry"

  if Application.compile_env(:geared, :cloud) do
    def topic do
      case Geared.Tenant.id() do
        nil -> @topic
        id -> "#{@topic}:#{id}"
      end
    end
  else
    def topic, do: @topic
  end

  @doc """
  Tells open pages that new rows arrived from `source`. Each open page
  loads its data again, so Geared tells them at most once in
  `config :geared, :broadcast_interval_ms` (10 s by default). Rows that
  arrive inside the interval get one message at its end.

  `config :geared, :broadcast, false` turns the messages off. The test
  configuration does that: async tests share the topic, so a message from
  one test would reload the open pages of the others.
  """
  def broadcast(source) do
    if Application.get_env(:geared, :broadcast, true), do: throttled_broadcast(source), else: :ok
  end

  defp throttled_broadcast(source) do
    interval = Application.get_env(:geared, :broadcast_interval_ms, 10_000)
    topic = topic()
    state = broadcast_state(topic)
    previous = :atomics.get(state, 1)
    now = System.monotonic_time(:millisecond)

    cond do
      now - previous >= interval and :atomics.compare_exchange(state, 1, previous, now) == :ok ->
        Phoenix.PubSub.broadcast(Geared.PubSub, topic, {:ingested, source})

      # Slot 2 is 1 while a message for the end of the interval waits.
      :atomics.compare_exchange(state, 2, 0, 1) == :ok ->
        Task.Supervisor.start_child(Geared.TaskSupervisor, fn ->
          Process.sleep(max(previous + interval - now, 0))
          :atomics.put(state, 2, 0)
          :atomics.put(state, 1, System.monotonic_time(:millisecond))
          Phoenix.PubSub.broadcast(Geared.PubSub, topic, {:ingested, source})
        end)

        :ok

      true ->
        :ok
    end
  end

  # The time of the last message, and whether a later message waits.
  defp broadcast_state(topic) do
    key = {__MODULE__, topic}

    with nil <- :persistent_term.get(key, nil) do
      state = :atomics.new(2, [])
      :atomics.put(state, 1, System.monotonic_time(:millisecond) - 1_000_000_000)
      :persistent_term.put(key, state)
      state
    end
  end

  @doc """
  Inserts rows into `schema` and returns the number of inserted rows.
  Only the attributes on the allowlist stay (`Geared.Ingest.Attributes`).
  A row with a known `source_key` or `record_hash` is skipped, so a second
  insert of the same rows inserts nothing. The facts
  of the sessions of the rows (`Geared.Activity.SessionFacts`) follow, and
  the sessions go to the rollup queue (`Geared.Rollups`), in the same
  transaction.
  """
  def insert(schema, rows) do
    returning =
      if schema == Event, do: [:id, :session_id, :time, :kind], else: [:id, :session_id, :time]

    {:ok, count} =
      Repo.transaction(fn ->
        inserted =
          schema
          |> new_rows(rows)
          |> Enum.map(fn row ->
            Map.update!(row, :attributes, &Geared.Ingest.Attributes.take/1)
          end)
          |> Enum.chunk_every(1000)
          |> Enum.flat_map(fn chunk ->
            {_, inserted} =
              Repo.insert_all(schema, chunk,
                on_conflict: :nothing,
                returning: returning
              )

            inserted
          end)

        if inserted != [] do
          ids = Enum.map(inserted, & &1.id)
          changed = SessionFacts.add_inserted(schema, ids)

          if Enum.any?(rows, &(&1.attributes["host.name"] || &1[:data]["device_id"])) do
            Geared.Activity.SessionDevices.record(schema, ids)
          end

          Rollups.enqueue_inserted(inserted, changed)
          Geared.Outcomes.refresh_first_links(links(rows))
        end

        length(inserted)
      end)

    count
  end

  # The rows without a stored `record_hash` (`Geared.Ingest.put_hashes/1`),
  # each hash once. The hash has a plain index, not a unique one: an
  # exporter sends a batch again seconds after the first one, when its rows
  # are stored, and a unique index would make concurrent inserts of the
  # same rows wait for each other.
  defp new_rows(schema, rows) do
    {hashed, other} = Enum.split_with(rows, &is_integer(&1[:record_hash]))
    hashes = Enum.map(hashed, & &1.record_hash)

    stored =
      if hashes == [],
        do: MapSet.new(),
        else:
          from(r in schema, where: r.record_hash in ^hashes, select: r.record_hash)
          |> Repo.all()
          |> MapSet.new()

    hashed
    |> Enum.reject(&MapSet.member?(stored, &1.record_hash))
    |> Enum.uniq_by(& &1.record_hash)
    |> Enum.concat(other)
  end

  defp links(rows) do
    for %{kind: "pull_request", data: %{"url" => url}} <- rows, is_binary(url), do: url
  end

  @doc "The known team of each session in a hook batch."
  def session_teams([]), do: %{}

  def session_teams(ids) do
    from(f in SessionFacts,
      where: f.session_id in ^ids,
      group_by: f.session_id,
      select: {f.session_id, coalesce(max(f.otel_team), max(f.team))}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The time of the last row from each agent and source, as a map of
  `{agent, source}`.
  """
  def last_seen do
    # Walk the index backwards. Each lookup skips the previous pair and
    # starts at the newest event of the next pair.
    result =
      Repo.query!("""
      WITH RECURSIVE latest AS (
        (SELECT agent, source, time
         FROM events
         WHERE agent IS NOT NULL
         ORDER BY agent DESC, source DESC, time DESC
         LIMIT 1)
        UNION ALL
        SELECT e.*
        FROM latest l
        CROSS JOIN LATERAL (
          SELECT agent, source, time
          FROM events
          WHERE agent IS NOT NULL AND (agent, source) < (l.agent, l.source)
          ORDER BY agent DESC, source DESC, time DESC
          LIMIT 1
        ) e
      )
      SELECT agent, source, time AT TIME ZONE 'UTC' FROM latest
      """)

    Map.new(result.rows, fn [agent, source, time] -> {{agent, source}, time} end)
  end

  @doc """
  Whether Geared has an event of `person`, by the person of a row
  (`Geared.Analytics.Query.person_sql/1`). The expression index
  `events_person_time_index` answers it.
  """
  def person_seen?(person) do
    import Geared.Analytics.Query, only: [person_sql: 1]
    Repo.exists?(from e in Event, where: person_sql(e.attributes) == ^person)
  end
end
