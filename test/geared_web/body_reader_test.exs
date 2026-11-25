defmodule GearedWeb.BodyReaderTest do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn
  alias GearedWeb.BodyReader

  defp conn_with(body, gzip?) do
    conn = conn(:post, "/v1/logs", body)
    if gzip?, do: put_req_header(conn, "content-encoding", "gzip"), else: conn
  end

  test "returns the body under the limit and inflates gzip" do
    assert {:ok, "hello", _} = BodyReader.read_body(conn_with("hello", false), length: 100)

    assert {:ok, "hello", _} =
             BodyReader.read_body(conn_with(:zlib.gzip("hello"), true), length: 100)
  end

  test "stops at the limit for the received body and for the inflated body" do
    assert {:more, _, _} =
             BodyReader.read_body(conn_with(String.duplicate("x", 101), false), length: 100)

    bomb = :zlib.gzip(:binary.copy(<<0>>, 1_000_000))
    assert byte_size(bomb) < 2_000
    assert {:more, _, _} = BodyReader.read_body(conn_with(bomb, true), length: 10_000)
  end

  test "rejects a body that is not gzip" do
    assert {:error, :invalid_gzip} =
             BodyReader.read_body(conn_with("not gzip", true), length: 100)
  end
end
