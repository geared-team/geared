defmodule GearedCloud.OrganizationClosureTest do
  use GearedWeb.ConnCase, async: true
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Accounts.IngestToken, Ingest, Repo, Tenant}
  alias GearedCloud.{Membership, Operator, Organization, OrganizationAdmin, Organizations}

  setup %{conn: conn} do
    owner = user_fixture()
    manager = user_fixture()
    {:ok, _} = Operator.bootstrap(manager.email)
    {:ok, request} = GearedCloud.request(%{organization: "North", email: owner.email}, owner)
    :ok = GearedCloud.decide(request.id, "approved", manager)
    {:ok, slug} = Organizations.reserve(request)
    org = Repo.get_by!(Organization, slug: slug)

    %{
      conn: log_in_user(conn, owner),
      owner: Accounts.scope_for(owner),
      manager: Accounts.scope_for(manager),
      org: org
    }
  end

  test "only the owner can request closure with the exact slug", %{
    conn: conn,
    org: org,
    manager: manager
  } do
    admin = user_fixture()
    Repo.insert!(%Membership{org_id: org.id, email: admin.email, role: "admin"})
    visitor = log_in_user(build_conn(), admin)
    path = ~p"/o/#{org.slug}"

    form = fn session ->
      get(session, path)
      |> html_response(200)
      |> LazyHTML.from_document()
      |> LazyHTML.query("#close-organization")
    end

    assert Enum.empty?(form.(visitor))
    assert response(delete(visitor, path, organization: %{confirmation: org.slug}), 404)
    refute Enum.empty?(form.(conn))

    for value <- ["", org.name, org.slug <> " "] do
      assert redirected_to(delete(conn, path, organization: %{confirmation: value})) == path
    end

    assert {:ok, %{history: [], organization: %{suspended_at: nil}}} =
             OrganizationAdmin.details(manager, org.id)
  end

  test "a manager can cancel a request without losing data or tokens", %{
    conn: conn,
    org: %{id: id, slug: slug},
    owner: owner,
    manager: manager
  } do
    token =
      Tenant.run(id, fn ->
        Ingest.ingest("logs", Geared.Fixtures.request_log("retained"))
        {:ok, token, _} = Accounts.create_ingest_token(nil, %{name: "North"})
        token
      end)

    assert {:ok, ^id} = IngestToken.route(token)
    path = ~p"/o/#{slug}"
    assert redirected_to(delete(conn, path, organization: %{confirmation: slug})) == ~p"/o"
    assert response(get(conn, path), 404)
    assert :error = IngestToken.route(token)
    assert {:error, :unavailable} = OrganizationAdmin.reactivate(manager, id)
    assert {:error, :forbidden} = OrganizationAdmin.cancel_closure(owner, id)

    assert {:ok, %{closure_requested?: true, history: [request], organization: org}} =
             OrganizationAdmin.details(manager, id)

    assert request.action == "closure_requested"
    assert request.actor == owner.user.email
    assert request.inserted_at == org.suspended_at
    assert {:ok, canceled} = OrganizationAdmin.cancel_closure(manager, id)
    assert canceled.action == "closure_canceled"
    assert canceled.actor == manager.user.email
    assert {:error, :unavailable} = OrganizationAdmin.cancel_closure(manager, id)
    assert {:ok, ^id} = IngestToken.route(token)
    assert html_response(get(conn, path), 200)

    assert {:ok,
            %{closure_requested?: false, usage: %{events: 1}, history: [^canceled, ^request]}} =
             OrganizationAdmin.details(manager, id)
  end

  test "a closure request cannot replace or cancel an operator suspension", %{
    org: org,
    manager: manager,
    owner: owner
  } do
    assert {:ok, suspended} = OrganizationAdmin.suspend(manager, org.id)

    assert {:error, :forbidden} =
             OrganizationAdmin.request_closure(owner, org.slug, org.slug)

    assert {:error, :unavailable} = OrganizationAdmin.cancel_closure(manager, org.id)

    assert {:ok, %{closure_requested?: false, history: [^suspended]}} =
             OrganizationAdmin.details(manager, org.id)
  end
end
