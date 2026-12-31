defmodule Geared.Ingest.Buffer do
  @moduledoc """
  Batches prepared OTLP payloads and hook calls. Each caller waits for
  its own transaction. A timeout or a buffer crash leaves the outcome
  unknown, so the sender can retry.

  A task starts every second or when the buffer has 1,000 pending rows.
  The row limit includes writes in progress. An empty buffer accepts one
  payload even if it exceeds the limit.
  The buffer accepts new calls during a write. It keeps pending items
  for retry and tries to drain them at shutdown.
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

  @doc "Waits up to five seconds for a commit. A timeout does not cancel the write."
  def push(server \\ __MODULE__, item) do
    GenServer.call(server, {:push, Map.put(item, :tenant, Geared.Tenant.id())}, 5_000)
  catch
    :exit, _ -> {:error, :unavailable}
  end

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
  def handle_call({:push, item}, from, state) do
    total = state.rows + rows(item)

    # A single payload must be able to make progress after the queue drains.
    if state.rows > 0 and total > state.opts.max_rows do
      {:reply, {:error, :full}, state}
    else
      item = Map.put(item, :from, from)
      state = %{state | items: [item | state.items], rows: total}
      state = if pending(state) >= state.opts.batch_rows, do: start_flush(state), else: state
      {:noreply, state}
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

  defp store_opts(state), do: state.opts |> Map.take([:max_tries]) |> Map.to_list()

  defp pending(state), do: state.rows - Enum.sum_by(state.inflight, &rows/1)

  # One flush at a time, of at most `batch_rows` rows (and at least one
  # item). The buffer keeps the newest item first, and a batch stores the
  # oldest first.
  defp start_flush(%{task: nil, items: [_ | _]} = state) do
    {batch, rest} = take_batch(state)
    opts = store_opts(state)

    task =
      Task.Supervisor.async_nolink(Geared.TaskSupervisor, fn -> store_and_reply(batch, opts) end)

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

  defp store_and_reply(batch, opts) do
    batch
    |> Enum.group_by(& &1.tenant)
    |> Enum.flat_map(fn {id, items} -> store_tenant(id, items, opts) end)
  end

  defp store_tenant(id, items, opts) do
    {committed, dropped, waiting} =
      Geared.Tenant.run(id, fn -> Ingest.store_batch(items, opts) end)

    Enum.each(committed, &GenServer.reply(&1.from, :ok))
    Enum.each(dropped, &GenServer.reply(&1.from, {:error, :unavailable}))
    waiting
  catch
    kind, reason ->
      Logger.error(
        "Could not store ingest data for tenant #{inspect(id)}: #{Exception.format(kind, reason, __STACKTRACE__)}"
      )

      items
  end

  defp done(state, waiting) do
    finished = Enum.sum_by(state.inflight, &rows/1) - Enum.sum_by(waiting, &rows/1)

    if waiting != [],
      do: Logger.warning("Could not store #{length(waiting)} payloads yet, trying again.")

    %{
      state
      | task: nil,
        rows: state.rows - finished,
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

    state =
      done(%{state | inflight: batch, items: rest}, store_and_reply(batch, store_opts(state)))

    if state.items == rest,
      do: flush_now(state),
      else: {{:error, :unavailable}, state}
  end
end
