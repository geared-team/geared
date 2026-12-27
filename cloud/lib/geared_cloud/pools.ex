defmodule GearedCloud.Pools do
  @moduledoc "Limits organization pools per node. Only pools without clients can be evicted."
  use GenServer
  alias GearedCloud.DatabaseRoles

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def checkout(id) do
    case GenServer.call(__MODULE__, {:checkout, id}, :infinity) do
      {:ok, pid} -> pid
      :busy -> raise GearedCloud.PoolBusyError
      :error -> raise "Could not open the organization database"
    end
  end

  def release(id), do: GenServer.cast(__MODULE__, {:release, self(), id})

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    limit = String.to_integer(System.get_env("GEARED_CLOUD_POOL_LIMIT", "8"))
    if limit < 1, do: raise("GEARED_CLOUD_POOL_LIMIT must be positive")
    {:ok, %{limit: limit, pools: %{}, clients: %{}}}
  end

  @impl true
  def handle_call({:checkout, id}, {client, _}, state) do
    state = make_room(state, id)

    case open(state, id) do
      {:ok, pid} ->
        key = {client, id}
        clients = Map.put_new_lazy(state.clients, key, fn -> Process.monitor(client) end)
        pools = Map.put(state.pools, id, {pid, System.monotonic_time()})
        {:reply, {:ok, pid}, %{state | pools: pools, clients: clients}}

      error ->
        {:reply, error, state}
    end
  end

  defp make_room(state, id) do
    if map_size(state.pools) >= state.limit and not Map.has_key?(state.pools, id) do
      active = for {{_, org}, _} <- state.clients, do: org
      idle = Map.drop(state.pools, active)

      case Enum.min_by(idle, fn {_, {_, time}} -> time end, fn -> nil end) do
        nil ->
          state

        {org, {pid, _}} ->
          if Process.alive?(pid), do: Supervisor.stop(pid)
          %{state | pools: Map.delete(state.pools, org)}
      end
    else
      state
    end
  end

  defp open(state, id) do
    cond do
      Map.has_key?(state.pools, id) ->
        {:ok, elem(state.pools[id], 0)}

      map_size(state.pools) >= state.limit ->
        :busy

      true ->
        case Geared.Repo.start_link(DatabaseRoles.pool_options(id)) do
          {:ok, pid} -> {:ok, pid}
          _ -> :error
        end
    end
  rescue
    _ -> :error
  end

  @impl true
  def handle_cast({:release, client, id}, state) do
    {ref, clients} = Map.pop(state.clients, {client, id})
    if ref, do: Process.demonitor(ref, [:flush])
    {:noreply, %{state | clients: clients}}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, state) do
    {:noreply, %{state | clients: Map.reject(state.clients, fn {_, r} -> r == ref end)}}
  end

  def handle_info({:EXIT, pid, _}, state) do
    {:noreply, %{state | pools: Map.reject(state.pools, fn {_, {p, _}} -> p == pid end)}}
  end
end
