defmodule GearedWeb.IngestAuthTest do
  use GearedWeb.ConnCase, async: true

  import Geared.AccountsFixtures
  alias Geared.{Accounts, Ingest, Repo}
  alias Geared.Activity.Event
  alias Geared.Ingest.Payload

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # The team claim is on the resource and on the record, because record
  # attributes win over resource attributes when Geared flattens a body.
  defp logs(claimed_team) do
    %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", claimed_team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "1795611950000000000",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", "s1"),
                    attr("request_id", "r1"),
                    attr("team.name", claimed_team)
                  ]
                }
              ]
            }
          ]
        }
      ]
    }
  end

  defp post_logs(token, body) do
    conn = put_req_header(build_conn(), "content-type", "application/json")
    conn = if token, do: put_req_header(conn, "authorization", "Bearer #{token}"), else: conn
    post(conn, ~p"/v1/logs", Jason.encode!(body))
  end

  defp post_hook(token, team_header) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("x-geared-agent", "claude_code")
    |> put_req_header("x-geared-team", team_header)
    |> put_req_header("x-geared-repo", "https://github.com/acme/shop.git")
    |> post(
      ~p"/v1/hooks",
      Jason.encode!(%{
        "session_id" => "s2",
        "tool_use_id" => "t1",
        "tool_input" => %{"command" => "git commit -m x"},
        "tool_response" => %{"stdout" => "[main a07bb86] x"}
      })
    )
  end

  defp teams, do: Event |> Repo.all() |> Enum.map(& &1.attributes["team.name"])

  test "without any token, data needs no token and keeps its team.name" do
    assert post_logs(nil, logs("web")).status == 200
    assert teams() == ["web"]
  end

  test "the token decides the team over team.name and the hook header" do
    {:ok, token, _} = Accounts.create_ingest_token(team_fixture("web"), %{name: "laptops"})

    assert post_logs(token, logs("api")).status == 200
    assert post_hook(token, "api").status == 200
    assert teams() == ["web", "web"]

    # A new derive from the stored payload keeps the team of the token.
    Repo.delete_all(Event)
    Ingest.derive(Repo.one!(Payload))
    assert teams() == ["web"]
  end

  test "after the first token, data needs a valid token, also when all tokens are revoked" do
    {:ok, token, record} = Accounts.create_ingest_token(team_fixture("web"), %{name: "laptops"})

    assert post_logs(nil, logs("web")).status == 401
    assert post_logs("gt_wrong", logs("web")).status == 401

    Accounts.revoke_ingest_token(record.id)
    assert post_logs(token, logs("web")).status == 401
    assert post_logs(nil, logs("web")).status == 401
    assert teams() == []
  end
end
