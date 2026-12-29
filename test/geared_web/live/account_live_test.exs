defmodule GearedWeb.AccountLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  alias Geared.Accounts
  alias Geared.Accounts.Scope

  test "a person revokes their own token, and not the token of another person", %{conn: conn} do
    {:ok, bo_token, bo_record} =
      Accounts.create_ingest_token(user_fixture(role: "member"), %{name: "bo"})

    ana = user_fixture(role: "member", email: "ana@example.com")
    conn = log_in_user(conn, ana)
    {:ok, setup, _html} = live(conn, ~p"/setup")

    for name <- ["work laptop", "home laptop"],
        do: setup |> form("#own-token-form", own_token: %{name: name}) |> render_submit()

    [home, work] = Accounts.list_own_ingest_tokens(Scope.for_user(ana))
    {:ok, lv, _html} = live(conn, ~p"/account")
    assert has_element?(lv, "#token-#{work.id}", "Never")
    assert has_element?(lv, "#token-#{home.id}", "active")
    refute has_element?(lv, "#token-#{bo_record.id}")

    lv |> element("#token-#{work.id} button", "Revoke") |> render_click()
    assert has_element?(lv, "#token-#{work.id}", "revoked")

    assert [%{revoked_at: %DateTime{}}, %{revoked_at: nil}] =
             Enum.sort_by(
               Accounts.list_own_ingest_tokens(Scope.for_user(ana)),
               &(&1.id != work.id)
             )

    render_click(lv, "revoke", %{"id" => to_string(bo_record.id)})
    assert {:ok, _stamp} = Accounts.ingest_stamp(bo_token)
    assert 0 == Accounts.revoke_own_ingest_token(Scope.for_user(ana), work.id)

    assert for(
             %{email: email, action: action, time: %DateTime{}} <- Geared.Instance.recent(),
             email == ana.email,
             do: action
           ) == [
             "Revoked ingestion token #{work.id}",
             "Created ingestion token #{home.id}",
             "Created ingestion token #{work.id}"
           ]
  end

  test "the sidebar email and the account icon open the account page", %{conn: conn} do
    conn = log_in_user(conn, user_fixture(email: "ana@example.com"))
    {:ok, lv, _html} = live(conn, ~p"/setup")
    assert has_element?(lv, ~s(#current-user[href="/account"]), "ana@example.com")
    assert has_element?(lv, ~s(#nav-account-button[href="/account"]))
  end

  test "a server without people has no person tokens and points to the org token", %{conn: conn} do
    {:ok, lv, _html} = live(conn, ~p"/account")
    assert has_element?(lv, ~s(#no-person a[href="/setup"]))
    refute has_element?(lv, "#current-user")
  end
end
