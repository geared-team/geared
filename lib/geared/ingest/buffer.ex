defmodule Geared.Ingest.Buffer do
  @moduledoc """
  Holds the prepared OTLP bodies and hook calls of the endpoints
  (`Geared.Ingest.prepare/3` and `Geared.Ingest.prepare_hook/3`) in memory
  and stores them in batches (`Geared.Ingest.store/1`), so a request does
  not wait for the database.

  - A flush runs every second, or as soon as the buffer holds 1,000 rows.
    It runs in a task, so the buffer takes new bodies while it stores.
  - A flush that fails keeps its bodies, and the next flush tries them
    again. The bodies wait in memory while the database is slow or down.
    A body that Postgres refuses with a transient error gets
    `max_tries` tries (`Geared.Ingest.store/2`), so it cannot block the
    bodies behind it.
  - The buffer holds at most 50,000 rows. When it is full, `push/2` returns
    `{:error, :full}` and the endpoint answers 503 with `Retry-After`, so
    the agent sends the data again later.
  - At shutdown the buffer stores what it holds before the Repo stops. The
    Endpoint stops first, so no body arrives after the last flush.

  A crash of the machine loses the bodies of the last second: the endpoint
  answered 200 for them, so the agents do not send them again.

  `config :geared, Geared.Ingest.Buffer, enabled: false` turns it off. The
  test configuration does that, and the endpoints then store each body in
  the request.
  """

  use GenServer
  require Logger

  alias Geared.Ingest

  @defaults [flush_ms: 1_000, batch_rows: 1_000, max_rows: 50_000]

  def child_spec(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]},
      shutdown: 25_000
    }
  end

  def start_link(opts \\ []) do
    opts =
      @defaults
      |> Keyword.merge(Application.get_env(:geared, __MODULE__, []))
      |> Keyword.merge(opts)

    if Keyword.get(opts, :enabled, true),
      do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__)),
      else: :ignore
  end

  @doc "Adds a prepared body. Returns `:ok`, or `{:error, :full}`."
  def push(server \\ __MODULE__, item), do: GenServer.call(server, {:push, item})

  @doc """
  Stores everything that the buffer holds now, after the flush that runs.
  Returns `:ok`, or `{:error, :unavailable}` when the database does not
  answer.
  """
  def flush(server \\ __MODULE__), do: GenServer.call(server, :flush, :infinity)

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    schedule(opts[:flush_ms])

    {:ok,
     %{
       opts: Map.new(opts),
       items: [],
       rows: 0,
       task: nil,
       inflight: []
     }}
  end

  @impl true
  def handle_call({:push, item}, _from, state) do
    if state.rows >= state.opts.max_rows do
      {:reply, {:error, :full}, state}
    else
      state = %{state | items: [item | state.items], rows: state.rows + rows(item)}
      state = if pending(state) >= state.opts.batch_rows, do: start_flush(state), else: state
      {:reply, :ok, state}
    end
  end

  def handle_call(:flush, _from, state) do
    {result, state} = state |> await_flush() |> flush_now()
    {:reply, result, state}
  end

  @impl true
  def handle_info(:tick, state) do
    schedule(state.opts.flush_ms)
    {:noreply, start_flush(state)}
  end

  def handle_info({ref, waiting}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    state = done(state, waiting)
    # A backlog drains batch after batch, and a batch that waits for the
    # database waits for the next tick.
    state =
      if waiting == [] and pending(state) >= state.opts.batch_rows,
        do: start_flush(state),
        else: state

    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %Task{ref: ref}} = state) do
    {:noreply, failed(state, reason)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    case state |> await_flush() |> flush_now() do
      {:ok, _state} ->
        :ok

      {{:error, :unavailable}, state} ->
        Logger.error("Lost #{state.rows} rows at shutdown: the database does not answer.")
    end
  end

  defp schedule(ms), do: Process.send_after(self(), :tick, ms)

  defp rows(item), do: max(length(item.rows), 1)

  # `max_tries` (`Geared.Ingest.store/2`) when the options set it.
  defp store_opts(state), do: state.opts |> Map.take([:max_tries]) |> Map.to_list()

  defp pending(state), do: state.rows - Enum.sum_by(state.inflight, &rows/1)

  # One flush at a time, of at most `batch_rows` rows (and at least one
  # item). The buffer keeps the newest item first, and a batch stores the
  # oldest first.
  defp start_flush(%{task: nil, items: [_ | _]} = state) do
    {batch, rest} = take_batch(state)
    opts = store_opts(state)

    task =
      Task.Supervisor.async_nolink(Geared.TaskSupervisor, fn -> Ingest.store(batch, opts) end)

    %{state | task: task, inflight: batch, items: rest}
  end

  defp start_flush(state), do: state

  defp take_batch(state) do
    {batch, _rows, rest} =
      state.items
      |> Enum.reverse()
      |> Enum.reduce({[], 0, []}, fn item, {batch, count, rest} ->
        if batch == [] or (rest == [] and count + rows(item) <= state.opts.batch_rows),
          do: {[item | batch], count + rows(item), rest},
          else: {batch, count, [item | rest]}
      end)

    {Enum.reverse(batch), rest}
  end

  # `waiting` are the items of the batch that wait for the database
  # (`Geared.Ingest.store/1`). They go back behind the newer items, so they
  # are the oldest part of the next batch.
  defp done(state, waiting) do
    stored = Enum.sum_by(state.inflight, &rows/1) - Enum.sum_by(waiting, &rows/1)

    if waiting != [],
      do: Logger.warning("Could not store #{length(waiting)} payloads yet, trying again.")

    %{
      state
      | task: nil,
        rows: state.rows - stored,
        items: state.items ++ Enum.reverse(waiting),
        inflight: []
    }
  end

  # The failed batch goes back behind the newer items, so it is the oldest
  # part of the next batch.
  defp failed(state, reason) do
    Logger.warning(
      "Could not store #{length(state.inflight)} payloads, trying again: #{inspect(reason)}"
    )

    %{state | task: nil, items: state.items ++ Enum.reverse(state.inflight), inflight: []}
  end

  defp await_flush(%{task: nil} = state), do: state

  defp await_flush(%{task: task} = state) do
    case Task.yield(task, :infinity) do
      {:ok, waiting} -> done(state, waiting)
      {:exit, reason} -> failed(state, reason)
    end
  end

  # Batch after batch, until the buffer is empty or the database does not
  # answer.
  defp flush_now(%{items: []} = state), do: {:ok, state}

  defp flush_now(state) do
    {batch, rest} = take_batch(state)
    state = done(%{state | inflight: batch, items: rest}, Ingest.store(batch, store_opts(state)))

    if state.items == rest,
      do: flush_now(state),
      else: {{:error, :unavailable}, state}
  end
end
