defmodule GearedCloud.RequestsLiveTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.Repo
  alias GearedCloud.AccessRequest

  alias GearedCloud.Operator

  defp operator do
    user = user_fixture()
    {:ok, _} = Operator.bootstrap(user.email)
    user
  end

  test "open installations and regular administrators cannot review requests", %{conn: conn} do
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/operator/requests")
    conn = log_in_user(conn, user_fixture(role: "admin"))
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/operator/requests")
  end

  test "an operator can record one decision even when another tab has stale data", %{
    conn: conn
  } do
    user = operator()
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/operator/requests")
    attrs = %{organization: "Acme", email: "Owner@example.com"}
    view |> form("#request-form", request: attrs) |> render_submit()
    request = Repo.one!(AccessRequest)
    assert request.requested_by == user.email
    assert request.email == "owner@example.com"
    assert has_element?(view, "#pending", "Acme")

    view
    |> form("#request-form", request: %{organization: " ACME ", email: request.email})
    |> render_submit()

    assert has_element?(view, "#request-form", "already has a pending request")
    {:ok, stale, _} = live(conn, ~p"/operator/requests")
    view |> element("#approved-#{request.id}") |> render_click()
    assert has_element?(view, "#decisions", "Approved by #{user.email}")
    stale |> element("#declined-#{request.id}") |> render_click()
    assert has_element?(stale, "#decisions", "Approved by #{user.email}")

    email = user.email

    assert %{status: "approved", decided_by: ^email, decided_at: %DateTime{}} =
             Repo.one!(AccessRequest)

    refute Geared.Accounts.get_user_by_email(request.email)
    refute_received {:email, %{to: [{"", "owner@example.com"}]}}
  end

  test "declining a request allows a new review and keeps the original decision", %{
    conn: conn
  } do
    user = operator()
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/operator/requests")
    attrs = %{organization: "Acme", email: "owner@example.com"}
    view |> form("#request-form", request: attrs) |> render_submit()
    request = Repo.one!(AccessRequest)
    view |> element("#declined-#{request.id}") |> render_click()
    view |> form("#request-form", request: attrs) |> render_submit()
    assert has_element?(view, "#decisions", "Declined by #{user.email}")
    assert has_element?(view, "#pending", "Acme")
    assert Repo.aggregate(AccessRequest, :count) == 2
  end

  test "removing the operator blocks changes in an open browser tab", %{conn: conn} do
    manager = Geared.Accounts.scope_for(operator())
    user = user_fixture()
    {:ok, grant} = Operator.grant(manager, user.email, "reviewer")
    conn = log_in_user(conn, user)
    {:ok, view, _} = live(conn, ~p"/operator/requests")
    {:ok, :revoked} = Operator.revoke(manager, grant.id)

    view
    |> form("#request-form", request: %{organization: "Acme", email: "owner@example.com"})
    |> render_submit()

    assert_redirect(view, "/")
    refute Repo.exists?(AccessRequest)
  end
end
