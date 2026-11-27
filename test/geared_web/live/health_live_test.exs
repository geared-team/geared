defmodule GearedWeb.HealthLiveTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures

  defp row(person), do: ~s(tr[data-person="#{person}"])

  setup do
    user_fixture(email: "pia@example.com", teams: ["platform"])
    user_fixture(email: "bo@example.com", teams: ["billing"])
    :ok
  end

  test "a member sees only their own row", %{conn: conn} do
    member = user_fixture(email: "mia@example.com", teams: ["platform"])
    {:ok, view, _html} = live(log_in_user(conn, member), ~p"/health")

    assert has_element?(view, row("mia@example.com"))
    refute has_element?(view, row("pia@example.com"))
    refute has_element?(view, row("bo@example.com"))
  end

  test "a lead sees the people of their teams", %{conn: conn} do
    lead = user_fixture(email: "lea@example.com", role: "lead", teams: ["platform"])
    {:ok, view, _html} = live(log_in_user(conn, lead), ~p"/health")

    assert has_element?(view, row("pia@example.com"))
    refute has_element?(view, row("bo@example.com"))
  end

  test "an admin sees everyone, with missing signals that link the setup", %{conn: conn} do
    admin = user_fixture(role: "admin")
    {:ok, view, _html} = live(log_in_user(conn, admin), ~p"/health")

    assert has_element?(view, row("bo@example.com"))

    assert has_element?(
             view,
             ~s(#{row("pia@example.com")} td[data-signal="otel"][data-state="missing"] a[href="/setup#claude-settings"])
           )

    assert has_element?(
             view,
             ~s(#{row("pia@example.com")} td[data-signal="skills"][data-state="unknown"])
           )

    assert has_element?(view, "#summary-hook", "Hook: 0 of 2 people send it.")
    assert has_element?(view, "#summary-skills", "Skill list: unknown for all people")
  end
end
