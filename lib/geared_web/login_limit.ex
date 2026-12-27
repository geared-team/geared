defmodule GearedWeb.LoginLimit do
  @moduledoc """
  Counts login attempts on this node. Each counter expires from the first attempt.

  Without GEARED_TRUSTED_PROXIES, clients behind the same proxy share its
  quota on each node. Connections without peer data share a separate quota.

  List exact IP addresses separated by commas. Trust only proxies that
  replace X-Forwarded-For or append the address they observed. For Caddy,
  list its stable upstream peer IP. For Fly, list the verified proxy peer
  IPs and the app IP that Fly appends. Leave the list empty if the peer
  addresses can change ownership.
  """

  use GenServer
  import Plug.Conn

  def start_link(_), do: GenServer.start_link(__MODULE__, %{}, name: __MODULE__)

  @impl true
  def init(state), do: {:ok, state}

  def limit_login(conn, action) do
    if allow?(action, client(conn.remote_ip, conn.req_headers)) do
      conn
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_resp(429, "Too many attempts. Try again in one minute.")
      |> halt()
    end
  end

  def client(socket) do
    case Phoenix.LiveView.get_connect_info(socket, :peer_data) do
      %{address: address} when is_tuple(address) ->
        client(address, Phoenix.LiveView.get_connect_info(socket, :x_headers) || [])

      _ ->
        :unknown
    end
  end

  def client(peer, headers, proxies \\ System.get_env("GEARED_TRUSTED_PROXIES", "")) do
    trusted =
      for ip <- String.split(proxies, ",", trim: true), {:ok, address} <- [parse(ip)], do: address

    with true <- peer in trusted,
         [chain] <- for({"x-forwarded-for", value} <- headers, do: value) do
      chain
      |> String.split(",")
      |> Enum.reverse()
      |> Enum.reduce_while(peer, fn ip, _ ->
        case parse(ip) do
          {:ok, address} -> if address in trusted, do: {:cont, peer}, else: {:halt, address}
          {:error, _} -> {:halt, peer}
        end
      end)
    else
      _ -> peer
    end
  end

  defp parse(ip), do: ip |> String.trim() |> :binary.bin_to_list() |> :inet.parse_strict_address()

  def allow?(action, address), do: GenServer.call(__MODULE__, {{action, address}, 30, 60})

  def send_link?(address, email) do
    allow?(:send, address) and is_binary(email) and byte_size(email) <= 4 * 160 and
      GenServer.call(
        __MODULE__,
        {{:email, :crypto.hash(:sha256, email |> String.trim() |> String.downcase())}, 3, 300}
      )
  end

  @impl true
  def handle_call({key, limit, seconds}, _from, counts) do
    count = Map.get(counts, key, 0)
    if count == 0, do: Process.send_after(self(), {:expire, key}, seconds * 1000)
    {:reply, count < limit, Map.put(counts, key, min(count + 1, limit))}
  end

  @impl true
  def handle_info({:expire, key}, counts), do: {:noreply, Map.delete(counts, key)}
end
