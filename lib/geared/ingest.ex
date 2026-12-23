defmodule Geared.Ingest do
  @moduledoc """
  Receives OTLP payloads from the agents, stores them and derives activity
  rows from them.

  Geared stores only the fields of the OTLP schema, the attributes on the
  allowlist (`Geared.Ingest.Attributes`), and a log body only when it is an
  event name (`scrub/2`). Everything else, such as unknown keys, such as prompt text, tool arguments, the host name
  and error messages, is removed before Geared stores anything. The
  scrubbed payload is stored first and on its own, so derivation can fail
  on an unknown shape without losing data, and `derive/1` can run again
  later.

  The rows come from the request body before scrubbing, so a derived field
  such as a command prefix survives. The rows read only the fields of the
  schema (`Geared.Ingest.Otlp`), and `Geared.Activity.insert/3` keeps only
  the attributes on the allowlist. A later `derive/1` from the stored
  payload cannot recover those fields.

  `stamp` holds the attributes of the ingest token that sent the data
  (`Geared.Accounts.ingest_stamp/1`): the `team.name` of a team token or
  the `user.email` of a person token. They replace the same attributes on
  every row, so a client cannot claim another team or person. The payload
  keeps the stamp, so `derive/1` gives the same rows.
  """

  require Logger
  import Ecto.Query, only: [from: 2]

  alias Geared.{Activity, Repo}
  alias Geared.Activity.{Event, MetricPoint}
  alias Geared.Ingest.{Attributes, Buffer, Hook, Normalize, Otlp, Payload, Protobuf}

  @max_tries 10

  @doc """
  Stores an OTLP body in the OTLP/JSON shape and derives its rows, in the
  request. Returns the payload. The OTLP endpoints use `accept/3`.
  """
  def ingest(signal, body, stamp \\ %{}) when signal in ["metrics", "logs"] and is_map(stamp) do
    case signal |> prepare(body, stamp) |> store_item(@max_tries) do
      {:ok, payload} ->
        Activity.broadcast(signal)
        payload

      :dropped ->
        nil

      _waits ->
        raise DBConnection.ConnectionError, "The database did not store the payload. Try again."
    end
  end

  @doc """
  Takes an OTLP body from the endpoints. The body goes to the buffer
  (`Geared.Ingest.Buffer`), which stores it within about a second, so the
  request does not wait for the database. Returns `{:error, :full}` when the
  buffer is full. Without the buffer (the test configuration turns it off),
  the body is stored in the request.
  """
  def accept(signal, body, stamp \\ %{}) when signal in ["metrics", "logs"] and is_map(stamp) do
    signal |> prepare(body, stamp) |> enqueue()
  end

  defp enqueue(item) do
    cond do
      Process.whereis(Buffer) ->
        Buffer.push(item)

      store([item]) == [] ->
        :ok

      true ->
        raise DBConnection.ConnectionError, "The database did not store the payload. Try again."
    end
  end

  @doc """
  The scrubbed payload and the derived rows of an OTLP body, without the
  database. A body that does not derive keeps its payload and has no rows.
  """
  def prepare(signal, body, stamp) do
    {schema, rows} =
      try do
        derived_rows(signal, body, stamp)
      rescue
        e ->
          Logger.error("Could not derive a #{signal} payload: #{Exception.message(e)}")
          {schema(signal), []}
      end

    %{
      signal: signal,
      body: scrub(signal, body),
      stamp: stamp,
      schema: schema,
      rows: rows,
      tries: 0
    }
  end

  @doc """
  Stores prepared items (`prepare/3` and `prepare_hook/3`) in one
  transaction: the OTLP payloads and their rows first, then the hook rows,
  which can take their team from those rows. Returns the items that wait
  for the database, so the caller can try them again: `[]` when all are
  stored.

  When the database does not answer, all items wait. When the batch fails
  with any other error, each item is stored on its own (`store_item/2`), so
  one bad item does not lose or block the others. Each item is stored in one
  step, so an item is never stored twice.

  An item that Postgres refuses with a transient error (`transient?/1`)
  waits for the next try. After `max_tries` such tries (default
  #{@max_tries}), the item is a fault: it keeps its payload without rows,
  else it is dropped. A database that does not answer does not count as a
  try, so an outage never drops an item.
  """
  def store(items, opts \\ [])
  def store([], _opts), do: []

  def store(items, opts) do
    {hooks, otlp} = Enum.split_with(items, &(&1.signal == "hook"))

    Repo.transaction(fn ->
      insert_otlp(otlp)
      insert_hooks(hooks)
    end)

    broadcast(items)
    []
  rescue
    # The transaction stored nothing.
    DBConnection.ConnectionError ->
      items

    e ->
      Logger.warning(
        "Could not store a batch of #{length(items)} payloads: #{Exception.message(e)}"
      )

      store_each(items, Keyword.get(opts, :max_tries, @max_tries))
  end

  # Stores the items one by one. An item that Postgres refuses with a
  # transient error waits with one more try, and the items after it go on.
  # When the database does not answer, the rest waits without a try.
  defp store_each(items, max_tries) do
    {retry, stored, rest} =
      items
      |> Enum.with_index()
      |> Enum.reduce_while({[], [], []}, fn {item, i}, {retry, stored, []} ->
        case store_item(item, max_tries) do
          :wait -> {:halt, {retry, stored, Enum.drop(items, i)}}
          :retry -> {:cont, {[%{item | tries: item.tries + 1} | retry], stored, []}}
          _stored_or_dropped -> {:cont, {retry, [item | stored], []}}
        end
      end)

    broadcast(stored)
    Enum.reverse(retry, rest)
  end

  defp insert_otlp([]), do: :ok

  defp insert_otlp(items) do
    now = DateTime.utc_now()

    payloads =
      Enum.map(items, &%{signal: &1.signal, body: &1.body, stamp: &1.stamp, inserted_at: now})

    {_, ids} = Repo.insert_all(Payload, payloads, returning: [:id])

    items
    |> Enum.zip(ids)
    |> Enum.flat_map(fn {item, %{id: id}} ->
      Enum.map(item.rows, &{item.schema, Map.put(&1, :payload_id, id)})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.each(fn {schema, rows} -> Activity.insert(schema, rows) end)
  end

  # Returns the number of inserted rows.
  defp insert_hooks([]), do: 0

  defp insert_hooks(items) do
    rows = items |> Enum.flat_map(& &1.rows) |> put_session_teams()
    count = Activity.insert(Event, rows)

    {_, lists} =
      Repo.insert_all("session_skills", Enum.flat_map(items, & &1.skills),
        on_conflict: :nothing,
        conflict_target: [:session_id, :list],
        returning: [:session_id, :time]
      )

    changes =
      for %{session_id: id, time: time} <- lists || [] do
        %{session_id: id, time: DateTime.from_naive!(time, "Etc/UTC"), kind: "skill_list"}
      end

    Geared.Rollups.enqueue_inserted(changes, [])

    insert_contexts(Enum.flat_map(items, & &1.contexts))
    count
  end

  # Each send has the totals of the session so far, so the latest send of
  # a session wins. The client queues events with their time, so an older
  # send that arrives late does not replace a newer one. One insert cannot
  # touch a row twice, so a batch keeps the latest send of each session.
  defp insert_contexts([]), do: :ok

  defp insert_contexts(contexts) do
    latest =
      contexts
      |> Enum.group_by(& &1.session_id)
      |> Enum.map(fn {_, sends} -> Enum.max_by(sends, & &1.time, DateTime) end)

    update =
      from(c in "session_contexts",
        where: c.time <= fragment("EXCLUDED.time"),
        update: [
          set: [
            agent: fragment("EXCLUDED.agent"),
            time: fragment("EXCLUDED.time"),
            mcp_servers: fragment("EXCLUDED.mcp_servers"),
            skills: fragment("EXCLUDED.skills")
          ]
        ]
      )

    Repo.insert_all("session_contexts", latest,
      on_conflict: update,
      conflict_target: [:session_id]
    )
  end

  defp broadcast(items) do
    items |> Enum.map(& &1.signal) |> Enum.uniq() |> Enum.each(&Activity.broadcast/1)
  end

  # An item with its rows, else its payload alone, so `derive/1` can run
  # again later, else nothing: an item that does not store at all (such as a
  # string that Postgres refuses) is dropped, so it cannot block the buffer.
  # Returns `{:ok, payload}` or `:dropped`. After a transient error
  # (`transient?/1`) it returns `:wait` when the database does not answer,
  # and `:retry` when Postgres refused the item and the item has tries left,
  # so the same item is stored again later with its rows.
  defp store_item(%{signal: "hook"} = item, max_tries) do
    case attempt(fn -> Repo.transaction(fn -> insert_hooks([item]) end) end, item, max_tries) do
      {:error, e} ->
        Logger.error("Dropped hook rows that do not store: #{Exception.message(e)}")
        :dropped

      stored_or_retry ->
        stored_or_retry
    end
  end

  defp store_item(item, max_tries) do
    with {:error, e} <- attempt(fn -> insert_item(item, item.rows) end, item, max_tries) do
      case attempt(fn -> insert_item(item, []) end, item, max_tries) do
        {:ok, payload} ->
          Logger.error("Could not derive payload #{payload.id}: #{Exception.message(e)}")
          {:ok, payload}

        {:error, e} ->
          Logger.error(
            "Dropped a #{item.signal} payload that does not store: #{Exception.message(e)}"
          )

          :dropped

        waits ->
          waits
      end
    end
  end

  defp insert_item(item, rows) do
    {:ok, payload} =
      Repo.transaction(fn ->
        payload = Repo.insert!(%Payload{signal: item.signal, body: item.body, stamp: item.stamp})
        Activity.insert(item.schema, Enum.map(rows, &Map.put(&1, :payload_id, payload.id)))
        payload
      end)

    payload
  end

  defp attempt(fun, item, max_tries) do
    {:ok, fun.()}
  rescue
    DBConnection.ConnectionError ->
      :wait

    e ->
      if transient?(e) and item.tries + 1 < max_tries, do: :retry, else: {:error, e}
  end

  @transient ~w(deadlock_detected serialization_failure lock_not_available query_canceled)a

  @doc """
  True when `error` says that the database stored nothing now but can store
  the same item later: the database does not answer, or Postgres ended the
  statement for a deadlock, a serialization failure, a lock wait or a cancel.
  Such an item waits for the next try with its rows. Any other error is a
  fault of the item.
  """
  def transient?(%DBConnection.ConnectionError{}), do: true
  def transient?(%Postgrex.Error{postgres: %{code: code}}), do: code in @transient
  def transient?(_error), do: false

  @doc "Returns the client IDs of hooks that committed, including replays."
  def hook_batch(events, stamp) do
    items = for event <- events, item = batch_item(event, stamp), do: item

    with {:ok, accepted} <- write_hooks(items) do
      if accepted != [], do: Activity.broadcast("hook")
      {:ok, accepted}
    end
  end

  defp batch_item(%{"id" => id, "headers" => headers, "body" => body}, stamp)
       when is_map(headers) and is_map(body) do
    with true <-
           Enum.all?(headers, fn {key, value} ->
             String.starts_with?(key, "x-geared-") and is_binary(value)
           end),
         time when is_binary(time) <- headers["x-geared-time"],
         event_id = :crypto.hash(:sha256, id) |> Base.url_encode64(padding: false),
         %{rows: [%{agent: agent, session_id: session, time: at} | _]} = item
         when is_binary(agent) and session != "" <-
           prepare_hook(body, Map.put(headers, :event_id, event_id), stamp),
         # A fallback to the server clock would give a replay a different source key.
         true <- Integer.to_string(DateTime.to_unix(at, :millisecond)) == time do
      Map.put(item, :id, id)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp batch_item(_, _), do: nil

  defp write_hooks([]), do: {:ok, []}

  defp write_hooks(items) do
    case Repo.transaction(fn -> insert_hooks(items) end) do
      {:ok, _} -> {:ok, Enum.map(items, & &1.id)}
      {:error, _} -> :retry
    end
  rescue
    error in [
      Postgrex.Error,
      DBConnection.ConnectionError,
      DBConnection.EncodeError,
      Ecto.ChangeError,
      ArgumentError
    ] ->
      cond do
        transient?(error) ->
          :retry

        match?([_], items) ->
          {:ok, []}

        true ->
          {left, right} = Enum.split(items, div(length(items), 2))

          with {:ok, first} <- write_hooks(left),
               {:ok, last} <- write_hooks(right) do
            {:ok, first ++ last}
          end
      end
  end

  @doc """
  Stores the facts from an agent hook call. The hook JSON itself is not
  stored, because it has the command output. Returns the number of rows.
  """
  def hook(body, headers, stamp \\ %{}) when is_map(stamp) do
    item = prepare_hook(body, headers, stamp)
    {:ok, count} = Repo.transaction(fn -> insert_hooks([item]) end)
    if count > 0, do: Activity.broadcast("hook")
    count
  end

  @doc """
  Takes a hook call from the endpoint, through the buffer as `accept/3`.
  Returns `:ok`, or `{:error, :full}` when the buffer is full.
  """
  def accept_hook(body, headers, stamp \\ %{}) when is_map(stamp) do
    case prepare_hook(body, headers, stamp) do
      %{rows: [], skills: [], contexts: []} -> :ok
      item -> enqueue(item)
    end
  end

  @doc """
  The rows and the skill lists of a hook call, without the database. The
  team of a row without one comes from its session when the rows are stored
  (`store/1`).
  """
  def prepare_hook(body, headers, stamp) do
    {rows, {skills, contexts}} =
      body
      |> Hook.rows(headers)
      |> Enum.map(&stamp(&1, stamp))
      |> Enum.map_reduce({[], []}, fn row, {skills, contexts} ->
        {row, skills} = take_skills(row, skills)
        {row, contexts} = take_context(row, contexts)
        {row, {skills, contexts}}
      end)

    %{
      signal: "hook",
      body: nil,
      stamp: stamp,
      schema: Event,
      rows: rows,
      skills: skills,
      contexts: contexts,
      tries: 0
    }
  end

  # The context sizes of a turn end or a session end go to
  # `session_contexts` (`insert_contexts/1`). The event does not keep them.
  defp take_context(%{data: %{"geared_context" => context} = data} = row, contexts) do
    entry = %{
      session_id: row.session_id,
      agent: row.agent,
      time: row.time,
      mcp_servers: context["mcp_servers"],
      skills: context["skills"]
    }

    {%{row | data: Map.delete(data, "geared_context")}, [entry | contexts]}
  end

  defp take_context(row, contexts), do: {row, contexts}

  # The installed skills of a session start go to `session_skills`, one row
  # for each session and list, so the skills page reads a narrow table
  # (`Geared.Analytics.Skills`). The event keeps the hashes.
  defp take_skills(%{kind: "session_config", data: %{"skills" => skills} = data} = row, lists) do
    list = :crypto.hash(:sha256, JSON.encode!(skills)) |> Base.encode16(case: :lower)

    skill_list = %{
      session_id: row.session_id,
      time: row.time,
      list: binary_part(list, 0, 16),
      skills: skills
    }

    {%{row | data: Map.delete(data, "skills")}, [skill_list | lists]}
  end

  defp take_skills(row, lists), do: {row, lists}

  # Hook processes do not always get OTEL_RESOURCE_ATTRIBUTES. The team then
  # comes from the stored facts of the same session.
  defp put_session_teams(rows) do
    teams =
      rows
      |> Enum.reject(&Map.has_key?(&1.attributes, "team.name"))
      |> Enum.map(& &1.session_id)
      |> Enum.uniq()
      |> Activity.session_teams()

    Enum.map(rows, fn row ->
      case teams[row.session_id] do
        nil -> row
        team -> update_in(row.attributes, &Map.put_new(&1, "team.name", team))
      end
    end)
  end

  def derive(%Payload{} = payload) do
    {schema, rows} = derived_rows(payload.signal, payload.body, payload.stamp)
    rows = Enum.map(rows, &Map.put(&1, :payload_id, payload.id))
    Repo.transaction(fn -> Activity.insert(schema, rows) end)
  end

  defp derived_rows(signal, body, stamp) do
    rows =
      case signal do
        "metrics" -> body |> Otlp.metric_points() |> Enum.map(&Normalize.metric/1)
        "logs" -> body |> Otlp.events() |> Enum.map(&Normalize.event/1)
      end

    {schema(signal), rows |> Enum.map(&stamp(&1, stamp)) |> put_hashes()}
  end

  @stored ~w(name instrument temporality session_id start_time time value count attributes)a

  @doc """
  Gives each OTLP row a `record_hash`, so a payload that arrives twice adds
  its rows once (`Geared.Activity.insert/2`). An exporter sends a batch
  again after a timeout or a network error, also when Geared stored the
  first one. The second batch has the same records.

  The hash reads the name, the session, the times, the value and all
  attributes as they arrived, after the stamp. The attributes that Geared
  drops, such as `event.sequence`, keep two records apart that have the
  same stored fields. Two equal records in one payload get different
  hashes from their place in the payload, so both stay. `derive/1` reads
  the stored payload without the dropped attributes, so it gives other
  hashes: run it only for a payload without rows.
  """
  def put_hashes(rows) do
    {rows, _seen} =
      Enum.map_reduce(rows, %{}, fn row, seen ->
        fields = Map.take(row, @stored)
        n = Map.get(seen, fields, 0)
        {Map.put(row, :record_hash, record_hash({fields, n})), Map.put(seen, fields, n + 1)}
      end)

    rows
  end

  defp record_hash(term) do
    <<hash::signed-64, _::binary>> =
      :crypto.hash(:sha256, :erlang.term_to_binary(term, [:deterministic]))

    hash
  end

  defp schema("metrics"), do: MetricPoint
  defp schema("logs"), do: Event

  # The attributes of the token win over the attributes that the client sent.
  defp stamp(row, stamp), do: update_in(row.attributes, &Map.merge(&1, stamp))

  @allowed_sql "SELECT coalesce(jsonb_object_agg(key, value), '{}') FROM jsonb_each(attributes) WHERE key = ANY($1)"

  @doc """
  Removes from old rows and payloads what Geared no longer stores: the
  attributes that are not on the allowlist, and the error message of
  `api_error` rows. Geared stored them before the allowlist. It changes
  `batch` rows by ID at a time, and returns the number of changed rows of
  each table. A second run changes nothing.
  """
  def prune_stored(batch \\ 10_000) do
    keys = Attributes.keys()

    %{
      events:
        prune_rows("events", batch, fn from, to ->
          Repo.query!(
            """
            UPDATE events SET
              attributes = (#{@allowed_sql}),
              data = CASE WHEN kind = 'api_error' THEN data - 'error' ELSE data END
            WHERE id > $2 AND id <= $3
              AND (EXISTS (SELECT 1 FROM jsonb_object_keys(attributes) k WHERE k <> ALL($1))
                OR (kind = 'api_error' AND data ? 'error'))
            """,
            [keys, from, to],
            log: false
          ).num_rows
        end),
      metric_points:
        prune_rows("metric_points", batch, fn from, to ->
          Repo.query!(
            """
            UPDATE metric_points SET attributes = (#{@allowed_sql})
            WHERE id > $2 AND id <= $3
              AND EXISTS (SELECT 1 FROM jsonb_object_keys(attributes) k WHERE k <> ALL($1))
            """,
            [keys, from, to],
            log: false
          ).num_rows
        end),
      otlp_payloads:
        prune_rows("otlp_payloads", max(div(batch, 10), 1), fn from, to ->
          Repo.query!(
            "SELECT id, signal, body FROM otlp_payloads WHERE id > $1 AND id <= $2",
            [from, to],
            log: false
          ).rows
          |> Enum.count(fn [id, signal, body] ->
            scrubbed = scrub(signal, body)

            scrubbed != body and
              Repo.query!("UPDATE otlp_payloads SET body = $2 WHERE id = $1", [id, scrubbed],
                log: false
              ).num_rows == 1
          end)
        end)
    }
  end

  # Calls `fun` with each range of `batch` IDs of `table`, and sums the
  # results.
  defp prune_rows(table, batch, fun) do
    %{rows: [[first, last]]} =
      Repo.query!("SELECT coalesce(min(id), 1) - 1, coalesce(max(id), 0) FROM #{table}")

    first
    |> Stream.iterate(&(&1 + batch))
    |> Stream.take_while(&(&1 < last))
    |> Enum.sum_by(&fun.(&1, &1 + batch))
  end

  @doc """
  Keeps only what Geared stores from an OTLP body in the OTLP/JSON shape.
  The fields of the OTLP schema (`Geared.Ingest.Protobuf.fields/1`) are the
  known keys, so the JSON and the protobuf paths keep the same fields:

  - A key that the schema does not have for its message is removed, at every
    level, for example an unknown key at the top of the request body.
  - Every list of key-value pairs keeps only the attributes on the allowlist
    (`Geared.Ingest.Attributes`), at every level, also inside a
    `kvlistValue`.
  - A message field keeps only a map (or a list of maps), and a scalar
    field keeps only a scalar (or a list of scalars).
  - A log body or `eventName` stays only when it is an event name
    (`Geared.Ingest.Otlp.name?/1`), because some agents send free text there.
  """
  def scrub(signal, body), do: scrub_message(body, Protobuf.request(signal))

  defp scrub_message(%{} = map, message) do
    fields = Protobuf.fields(message)

    for {key, value} <- map,
        Map.has_key?(fields, key),
        keep_value?(key, value),
        {:ok, value} <- [scrub_field(fields[key], value)],
        into: %{},
        do: {key, value}
  end

  defp keep_value?("body", body), do: Otlp.name?(Otlp.any_value(body))
  defp keep_value?("eventName", name), do: Otlp.name?(name)
  defp keep_value?(_key, _value), do: true

  defp scrub_field({:msg, :key_value}, list) when is_list(list),
    do:
      {:ok, for(%{} = kv <- list, Attributes.keep?(kv["key"]), do: scrub_message(kv, :key_value))}

  defp scrub_field({:msg, message}, list) when is_list(list),
    do: {:ok, for(%{} = value <- list, do: scrub_message(value, message))}

  defp scrub_field({:msg, message}, %{} = value), do: {:ok, scrub_message(value, message)}
  defp scrub_field({:msg, _message}, _value), do: :drop

  defp scrub_field(_scalar, list) when is_list(list),
    do: if(Enum.all?(list, &scalar?/1), do: {:ok, list}, else: :drop)

  defp scrub_field(_scalar, value), do: if(scalar?(value), do: {:ok, value}, else: :drop)

  defp scalar?(value), do: is_binary(value) or is_number(value) or is_boolean(value)
end
