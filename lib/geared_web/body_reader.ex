defmodule GearedWeb.BodyReader do
  @moduledoc "Reads a whole request body and inflates it when the client sent it with gzip."

  @max_bytes 64_000_000

  def read_body(conn, opts \\ []) do
    with {:ok, body, conn} <- read_all(conn, opts, []) do
      case Plug.Conn.get_req_header(conn, "content-encoding") do
        ["gzip" | _] -> {:ok, :zlib.gunzip(body), conn}
        _ -> {:ok, body, conn}
      end
    end
  end

  defp read_all(conn, opts, acc) do
    case Plug.Conn.read_body(conn, Keyword.put_new(opts, :length, @max_bytes)) do
      {:ok, chunk, conn} -> {:ok, IO.iodata_to_binary([acc, chunk]), conn}
      {:more, chunk, conn} -> read_all(conn, opts, [acc, chunk])
      {:error, reason} -> {:error, reason}
    end
  end
end
