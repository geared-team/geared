defmodule GearedWeb.BodyReader do
  @moduledoc """
  Reads a whole request body, and inflates it when the client sent it with
  gzip. The size limit (`:length`, 64 MB by default) applies to the body as
  received and to the inflated body. A body over the limit returns `:more`,
  so `Plug.Parsers` answers 413.
  """

  @max_bytes 64_000_000

  def read_body(conn, opts \\ []) do
    max = Keyword.get(opts, :length, @max_bytes)

    with {:ok, body, conn} <- read_all(conn, opts, max, [], 0) do
      case Plug.Conn.get_req_header(conn, "content-encoding") do
        ["gzip" | _] -> gunzip(conn, body, max)
        _ -> {:ok, body, conn}
      end
    end
  end

  defp read_all(conn, opts, max, acc, size) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, chunk, conn} when size + byte_size(chunk) <= max ->
        {:ok, IO.iodata_to_binary([acc, chunk]), conn}

      {:more, chunk, conn} when size + byte_size(chunk) <= max ->
        read_all(conn, opts, max, [acc, chunk], size + byte_size(chunk))

      {status, chunk, conn} when status in [:ok, :more] ->
        {:more, chunk, conn}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp gunzip(conn, body, max) do
    z = :zlib.open()

    try do
      :zlib.inflateInit(z, 31)
      inflate(z, :zlib.safeInflate(z, body), max, [], 0, conn)
    rescue
      ErlangError -> {:error, :invalid_gzip}
    after
      :zlib.close(z)
    end
  end

  defp inflate(z, {status, output}, max, acc, size, conn) do
    size = size + IO.iodata_length(output)
    acc = [acc, output]

    cond do
      size > max -> {:more, "", conn}
      status == :finished -> {:ok, IO.iodata_to_binary(acc), conn}
      true -> inflate(z, :zlib.safeInflate(z, []), max, acc, size, conn)
    end
  end
end
