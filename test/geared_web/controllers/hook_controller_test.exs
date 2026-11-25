defmodule GearedWeb.HookControllerTest do
  use GearedWeb.ConnCase, async: true

  alias Geared.Activity.Event
  alias Geared.Repo

  test "stores the commit of a hook call and answers with an empty decision", %{conn: conn} do
    body = %{
      "session_id" => "s1",
      "tool_use_id" => "toolu_1",
      "tool_input" => %{"command" => "git commit -m x"},
      "tool_response" => %{"stdout" => "[main a07bb86] x"}
    }

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-geared-agent", "claude_code")
      |> put_req_header("x-geared-repo", "https://github.com/acme/shop.git")
      |> post(~p"/v1/hooks", Jason.encode!(body))

    assert json_response(conn, 200) == %{}
    assert [%{data: %{"sha" => "a07bb86", "repo" => "acme/shop"}}] = Repo.all(Event)
  end
end
