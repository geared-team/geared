defmodule Geared.Ingest.Buffer do
  @moduledoc """
  Holds the prepared OTLP bodies (`Geared.Ingest.prepare/3`) of the
  endpoints in memory and stores them in batches (`Geared.Ingest.store/1`),
  so a request does not wait for the database.

  - A flush runs every second, or as soon as the buffer holds 1,000 rows.
    It runs in a task, so the buffer takes new bodies while it stores.
  - A flush that fails keeps its bodies, and the next flush tries them
    again. The bodies wait in memory while the database is slow or down.
  - The buffer holds at most 50,000 rows. When it is full, `push/2` returns
    `{:error, :full}` and the endpoint answers 503 with `Retry-After`, so
    the agent sends the data again later.
  - At shutdown the buffer stores what it holds before the Repo stops. The
    Endpoint stops first, so no body arrives after the last flush.

  A crash of the machine loses the bodies of the last second: the endpoint
  answered 200 for them, so the agents do not send them again.

  `config :geared, Geared.Ingest.Buffer, enabled: false` turns it off. The
  test configuration does that, and `Geared.Ingest.accept/3` then stores
  each body in the request.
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
  Returns `:ok`, or `{:error, exception}` when the store fails.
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

  def handle_info({ref, _result}, %{task: %Task{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])
    {:noreply, done(state)}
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

      {{:error, e}, state} ->
        Logger.error("Lost #{state.rows} rows at shutdown: #{Exception.message(e)}")
    end
  end

  defp schedule(ms), do: Process.send_after(self(), :tick, ms)

  defp rows(item), do: max(length(item.rows), 1)

  defp pending(state), do: state.rows - Enum.sum_by(state.inflight, &rows/1)

  # One flush at a time. The buffer keeps the newest item first, and a batch
  # stores the oldest first.
  defp start_flush(%{task: nil, items: [_ | _]} = state) do
    batch = Enum.reverse(state.items)
    task = Task.Supervisor.async_nolink(Geared.TaskSupervisor, fn -> Ingest.store(batch) end)
    %{state | task: task, inflight: batch, items: []}
  end

  defp start_flush(state), do: state

  defp done(state) do
    %{state | task: nil, rows: state.rows - Enum.sum_by(state.inflight, &rows/1), inflight: []}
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
      {:ok, _result} -> done(state)
      {:exit, reason} -> failed(state, reason)
    end
  end

  defp flush_now(%{items: []} = state), do: {:ok, state}

  defp flush_now(state) do
    Ingest.store(Enum.reverse(state.items))
    {:ok, %{state | items: [], rows: 0}}
  rescue
    e -> {{:error, e}, state}
  end
end
