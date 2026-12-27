defmodule GearedCloud.OperatorsLiveTest do
  use GearedWeb.ConnCase, async: true
  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias GearedCloud.Operator
  alias Geared.Accounts

  test "bootstrap runs once and a confirmed account must claim a pending grant" do
    email = unique_user_email()
    assert {:ok, %{user_id: nil}} = Operator.bootstrap(email)
    assert {:error, :already_initialized} = Operator.bootstrap(unique_user_email())
    user = unconfirmed_user_fixture(email: email)
    Operator.activate(user)
    refute Operator.permission(Accounts.scope_for(user))
    token = extract_user_token(fn url -> Accounts.deliver_login_instructions(user, url) end)
    {:ok, {verified, _}} = Accounts.login_user_by_magic_link(token)
    Operator.activate(verified)
    assert Operator.permission(Accounts.scope_for(verified)) == "manager"
  end

  test "only managers grant access and each grant keeps its history", %{conn: conn} do
    manager = user_fixture()
    reviewer = user_fixture()
    {:ok, first} = Operator.bootstrap(manager.email)
    scope = Accounts.scope_for(manager)
    assert {:error, :unavailable} = Operator.revoke(scope, first.id)
    {:ok, view, _} = live(log_in_user(conn, manager), ~p"/operator/operators")

    view
    |> form("#grant-form", operator: %{email: reviewer.email, permission: "reviewer"})
    |> render_submit()

    assert has_element?(view, "#operators", reviewer.email)

    assert {:error, {:redirect, %{to: "/operator/requests"}}} =
             live(log_in_user(conn, reviewer), ~p"/operator/operators")

    assert {:error, :forbidden} =
             Operator.grant(Accounts.scope_for(reviewer), unique_user_email(), "manager")

    assert {:error, _} = Operator.grant(scope, String.upcase(reviewer.email), "manager")
    grant = Enum.find(Operator.list(), &(&1.email == reviewer.email))
    view |> element("#revoke-#{grant.id}") |> render_click()
    assert has_element?(view, "#operators", "Revoked by #{manager.email}")
    assert {:ok, _} = Operator.grant(scope, reviewer.email, "manager")
    assert length(Operator.list()) == 3
  end
end
