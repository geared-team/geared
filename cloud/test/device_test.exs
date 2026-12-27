defmodule GearedCloud.DeviceTest do
  use GearedWeb.ConnCase, async: true
  import Geared.AccountsFixtures
  alias Geared.{Accounts.IngestToken, Repo}
  alias GearedCloud.{DeviceGrant, Membership, Organization, Organizations}

  defp request(path, body) do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> post(path, JSON.encode!(body))
  end

  defp poll(start), do: request("/cloud/device/token", %{device_code: start["device_code"]})

  setup %{conn: conn} do
    owner = user_fixture()
    {:ok, request} = GearedCloud.request(%{organization: "North", email: owner.email}, owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    org = Repo.get_by!(Organization, slug: slug)
    start = request("/cloud/device/start", %{}) |> json_response(200)

    %{
      conn: log_in_user(conn, owner),
      org: org,
      start: start,
      params: %{device: %{slug: slug, code: start["user_code"]}}
    }
  end

  test "only the requesting CLI can collect a personal token once", %{
    conn: conn,
    org: org,
    start: start,
    params: params
  } do
    assert redirected_to(get(build_conn(), "/cloud/device")) == "/cloud/login"
    assert poll(start).status == 202
    stranger = log_in_user(build_conn(), user_fixture())
    assert redirected_to(post(stranger, "/cloud/device", params)) == "/cloud/device"
    assert poll(start).status == 202
    page = get(conn, "/cloud/device") |> html_response(200) |> LazyHTML.from_document()
    assert LazyHTML.query(page, "#approve-device") |> Enum.any?()
    assert post(conn, "/cloud/device", params).status == 200
    assert redirected_to(post(conn, "/cloud/device", params)) == "/cloud/device"
    assert %{"token" => token} = json_response(poll(start), 200)
    assert IngestToken.route(token) == {:ok, org.id}
    assert poll(start).status == 410
  end

  test "removal invalidates an approved grant before collection", %{
    conn: conn,
    org: org,
    start: start,
    params: params
  } do
    assert post(conn, "/cloud/device", params).status == 200
    Repo.delete!(Repo.get_by!(Membership, org_id: org.id))
    assert poll(start).status == 410
  end

  test "expired codes cannot be approved", %{conn: conn, start: start, params: params} do
    Repo.update_all(DeviceGrant, set: [expires_at: DateTime.utc_now(:second)])
    assert redirected_to(post(conn, "/cloud/device", params)) == "/cloud/device"
    assert poll(start).status == 410
  end
end
