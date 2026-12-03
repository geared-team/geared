defmodule GearedWeb.IngestAuthTest do
  use GearedWeb.ConnCase, async: true

  import Ecto.Query
  import Geared.AccountsFixtures
  import Geared.Fixtures, only: [otlp: 1]
  alias Geared.{Accounts, Ingest, Repo}
  alias Geared.Accounts.IngestToken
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
  defp emails, do: Event |> Repo.all() |> Enum.map(& &1.attributes["user.email"]) |> Enum.uniq()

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

  test "a person token names its person on every row, over the user.email of the client" do
    ana = user_fixture(email: "ana@acme.com")
    {:ok, token, _} = Accounts.create_ingest_token(ana, %{name: "work laptop"})

    # The fixture sends user.email "redacted-user.email".
    assert post_logs(token, otlp("claude_logs")).status == 200

    hook =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("x-geared-agent", "claude_code")
      |> post(
        ~p"/v1/hooks",
        Jason.encode!(%{
          "session_id" => "s2",
          "hook_event_name" => "Stop",
          "user_email" => "bo@acme.com"
        })
      )

    assert hook.status == 200
    assert Repo.exists?(from e in Event, where: e.session_id == "s2")
    assert emails() == ["ana@acme.com"]

    # A new derive gives the person of the token again, for the payload of
    # the endpoint and for a payload that `Ingest.ingest/3` stores.
    {:ok, ana_stamp} = Accounts.ingest_stamp(token)
    Ingest.ingest("logs", otlp("claude_logs"), ana_stamp)
    Repo.delete_all(Event)

    for payload <- Repo.all(Payload) do
      assert payload.stamp == %{"user.email" => "ana@acme.com"}
      Ingest.derive(payload)
    end

    assert emails() == ["ana@acme.com"]
  end

  test "a revoked person token and the token of a removed person get a 401" do
    ana = user_fixture()
    {:ok, revoked, record} = Accounts.create_ingest_token(ana, %{name: "old laptop"})
    {:ok, token, _} = Accounts.create_ingest_token(ana, %{name: "work laptop"})

    Accounts.revoke_ingest_token(record.id)
    assert post_logs(revoked, logs("web")).status == 401
    assert post_logs(token, logs("web")).status == 200

    # The database removes the person from the token. The token stays
    # revoked, so it does not become a token of the org.
    {:ok, _} = Accounts.delete_user(ana)
    assert post_logs(token, logs("web")).status == 401
    assert post_logs(nil, logs("web")).status == 401
  end

  test "a request sets last_used_at of its token at most once in 5 minutes" do
    {:ok, token, record} = Accounts.create_ingest_token(nil, %{name: "org"})
    last_used = fn -> Repo.get!(IngestToken, record.id).last_used_at end

    assert last_used.() == nil
    assert post_logs(token, logs("web")).status == 200
    first = last_used.()
    assert first

    old = DateTime.add(first, -240)
    Repo.update_all(IngestToken, set: [last_used_at: old])
    assert post_logs(token, logs("web")).status == 200
    assert last_used.() == old

    older = DateTime.add(first, -360)
    Repo.update_all(IngestToken, set: [last_used_at: older])
    assert post_logs(token, logs("web")).status == 200
    assert DateTime.compare(last_used.(), older) == :gt
  end
end
