defmodule GearedCloud.IngestTest do
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  import Geared.Fixtures, only: [request_log: 1]
  alias Geared.{Accounts, Ingest, Repo, Tenant}
  alias Geared.Accounts.IngestToken
  alias Geared.Activity.Event
  alias Geared.Ingest.{Buffer, Payload}

  setup do
    user = user_fixture()
    {:ok, request} = GearedCloud.request(%{organization: "Acme", email: user.email}, user)
    :ok = GearedCloud.decide(request.id, "approved", user)
    {:ok, slug} = GearedCloud.Organizations.reserve(request)
    org = Repo.get_by!(GearedCloud.Organization, slug: slug)
    %{id: org.id, owner: user, slug: slug}
  end

  defp post_data(conn, token, path, data) do
    conn
    |> recycle()
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-geared-agent", "claude_code")
    |> post(path, JSON.encode!(data))
  end

  test "tokens share the organization limit across endpoints and rejected payloads can retry", %{
    id: id,
    owner: owner,
    slug: slug,
    conn: conn
  } do
    manager = user_fixture()
    {:ok, _} = GearedCloud.Operator.bootstrap(manager.email)
    scope = Accounts.scope_for(manager)

    set_limit = fn limit ->
      assert {:ok, _} =
               GearedCloud.OrganizationAdmin.update_ingest_limit(scope, id, %{
                 ingest_requests_per_minute: limit
               })
    end

    [first, second] =
      Tenant.run(id, fn ->
        for name <- ["first", "second"] do
          {:ok, token, _} = Accounts.create_ingest_token(nil, %{name: name})
          token
        end
      end)

    {:ok, public, _} = Accounts.create_ingest_token(nil, %{name: "original"})
    set_limit.(1)
    opened = post(log_in_user(conn, owner), ~p"/o/#{slug}/open")
    {:ok, view, _} = live(opened, ~p"/setup/organization")
    assert has_element?(view, "#organization-ingest", "0 of 1")

    # The LiveView and the HTTP client share the sandbox connection.
    ingest = fn token, path, data ->
      Tenant.select(nil)
      post_data(conn, token, path, data)
    end

    Tenant.select(nil)
    token_request = build_conn() |> put_req_header("authorization", "Bearer " <> first)
    assert GearedWeb.IngestAuth.call(token_request, limit: 0).status == 429
    render_click(element(view, "#refresh-organization"))
    refute has_element?(view, "#organization-ingest-alert")

    assert ingest.(first, ~p"/v1/logs", request_log("first")).status == 200
    render_click(element(view, "#refresh-organization"))
    assert has_element?(view, "#organization-ingest-alert", "reached")
    refute has_element?(view, "#organization-ingest-alert", "429")

    assert ingest.(public, ~p"/v1/logs", request_log("public")).status == 200
    assert Repo.one!(Event).attributes["session.id"] == "public"

    hook = %{"session_id" => "second", "hook_event_name" => "Stop"}
    blocked = ingest.(second, ~p"/v1/hooks", hook)
    assert blocked.status == 429
    assert [seconds] = get_resp_header(blocked, "retry-after")
    assert String.to_integer(seconds) in 1..60
    assert Tenant.run(id, fn -> Repo.aggregate(Event, :count) end) == 1

    set_limit.(3)
    send(view.pid, :refresh_quota)
    assert has_element?(view, "#organization-ingest", "2 of 3")
    assert has_element?(view, "#organization-ingest-alert", "HTTP 429 for 1 request")
    refute has_element?(view, "#organization-ingest-alert", "reached")
    assert ingest.(second, ~p"/v1/hooks", hook).status == 200
    assert Tenant.run(id, fn -> Repo.aggregate(Event, :count) end) == 2

    {:ok, request} = GearedCloud.request(%{organization: "Other", email: owner.email}, owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, other} = GearedCloud.Organizations.reserve(request)
    {:ok, isolated, _} = live(post(opened, ~p"/o/#{other}/open"), ~p"/setup/organization")
    assert has_element?(isolated, "#organization-ingest", "0 of 6000")
    refute has_element?(isolated, "#organization-ingest-alert")
  end

  test "a quota warning survives the minute boundary without carrying over usage", %{
    conn: conn,
    id: id,
    owner: owner,
    slug: slug
  } do
    alias GearedWeb.IngestAuth
    opened = post(log_in_user(conn, owner), ~p"/o/#{slug}/open")
    {:ok, view, _} = live(opened, ~p"/setup/organization")
    minute = Integer.floor_div(System.monotonic_time(:second), 60)
    previous = {minute - 1, {:organization_rejected, id}}
    expired = {minute - 2, {:organization_rejected, id}}
    usage = {minute - 1, {:organization, id}}
    :ets.insert(IngestAuth, [{usage, 6001}, {previous, 1}, {expired, 3}])

    IngestAuth.expire_limits()
    refute :ets.member(IngestAuth, expired)
    refute :ets.member(IngestAuth, usage)
    send(view.pid, :refresh_quota)
    assert has_element?(view, "#organization-ingest", "0 of 6000")
    assert has_element?(view, "#organization-ingest-alert", "previous minute")
    assert has_element?(view, "#organization-ingest-alert", "HTTP 429 for 1 request")
    refute has_element?(view, "#organization-ingest-alert", "reached")
  end

  test "recycled requests authenticate and store data only in the token's organization", %{
    id: id,
    conn: conn
  } do
    {:ok, public, _} = Accounts.create_ingest_token(nil, %{name: "original"})

    {:ok, token, record} =
      Tenant.run(id, fn -> Accounts.create_ingest_token(team_fixture("web"), %{name: "agent"}) end)

    unknown = String.replace_prefix(token, "gto_#{id}_", "gto_9223372036854775807_")
    assert post_data(conn, unknown, ~p"/v1/logs", request_log("unknown")).status == 401

    conn = post_data(conn, token, ~p"/v1/logs", request_log("shared"))
    assert conn.status == 200
    assert Tenant.id() == nil
    refute Repo.exists?(Event)

    start_supervised!({Buffer, enabled: true, batch_rows: 1})

    conn =
      post_data(conn, token, ~p"/v1/hooks", %{
        "session_id" => "shared",
        "hook_event_name" => "Stop"
      })

    assert conn.status == 200
    assert Tenant.id() == nil
    refute Repo.exists?(Event)

    assert post_data(conn, public, ~p"/v1/logs", request_log("shared")).status == 200
    assert Repo.aggregate(Event, :count) == 1

    Tenant.run(id, fn ->
      assert Enum.map(Repo.all(Event), & &1.attributes["team.name"]) == ["web", "web"]
      assert Repo.get!(IngestToken, record.id).last_used_at
      Accounts.revoke_ingest_token(record.id)
    end)

    Repo.update_all(IngestToken, set: [token_hash: IngestToken.hash(token)])
    assert post_data(conn, token, ~p"/v1/logs", request_log("revoked")).status == 401
    assert Tenant.id() == nil
    assert Repo.aggregate(Payload, :count) == 1
  end

  @tag :capture_log
  test "a failed tenant selection keeps the request until a successful retry", %{id: id} do
    buffer = start_supervised!({Buffer, enabled: true, flush_ms: 60_000})
    item = Ingest.prepare("logs", request_log("retry"), %{})
    request = :gen_server.send_request(buffer, {:push, Map.put(item, :tenant, id)})

    Repo.transaction(fn -> assert {:error, :unavailable} = Buffer.flush(buffer) end)
    assert :timeout = :gen_server.wait_response(request, 0)
    assert :ok = Buffer.flush(buffer)
    assert {:reply, :ok} = :gen_server.wait_response(request, 0)
    refute Repo.exists?(Payload)
    assert Tenant.run(id, fn -> Repo.aggregate(Payload, :count) end) == 1
  end

  test "one background flush stores matching request IDs in separate schemas", %{id: id} do
    buffer = start_supervised!({Buffer, enabled: true, batch_rows: 2, flush_ms: 60_000})
    item = Ingest.prepare("logs", request_log("shared"), %{})
    request = :gen_server.send_request(buffer, {:push, Map.put(item, :tenant, id)})
    assert :ok = Buffer.push(buffer, item)
    assert {:reply, :ok} = :gen_server.wait_response(request, 1_000)
    assert Repo.aggregate(Event, :count) == 1
    assert Tenant.run(id, fn -> Repo.aggregate(Event, :count) end) == 1
  end
end
