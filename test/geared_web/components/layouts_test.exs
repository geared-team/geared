defmodule GearedWeb.LayoutsTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  import Geared.Fixtures

  @groups %{
    "people" => ~w(adoption attention sessions),
    "cost" => ~w(spend context),
    "improve" => ~w(practices toolset permissions changes),
    "workspace" => ~w(setup data-health settings admin)
  }

  defp admin(conn), do: log_in_user(conn, user_fixture(role: "admin"))

  test "the collapsed date bar shows late events and pending summaries together", %{conn: conn} do
    yesterday = DateTime.add(DateTime.utc_now(), -1, :day) |> DateTime.to_unix(:nanosecond)
    path = ["resourceLogs", Access.at(0), "scopeLogs", Access.at(0), "logRecords", Access.at(0)]

    Geared.Ingest.ingest(
      "logs",
      put_in(request_log("old"), path ++ ["timeUnixNano"], "#{yesterday}")
    )

    {:ok, view, _} = live(admin(conn), ~p"/spend")
    assert has_element?(view, "#range-status-toggle[aria-expanded=false]", "Data is late")
    assert has_element?(view, "#range-status-toggle", "Updates pending")

    Geared.Ingest.ingest("logs", request_log("new"))
    render_patch(view, ~p"/spend?range=7d")
    refute has_element?(view, "#range-status-toggle", "Data is late")
    assert has_element?(view, "#range-status-toggle", "Updates pending")
  end

  test "the menu keeps the range and the page filters of the URL, not the dimensions", %{
    conn: conn
  } do
    team_fixture("growth")
    conn = admin(conn)

    {:ok, view, _} = live(conn, ~p"/sessions?range=7d&team=growth&model=claude-opus-5-5")
    assert has_element?(view, ~s(#nav-link-spend[href="/spend?range=7d&team=growth"]))
    assert has_element?(view, ~s(#home-logo[href="/?range=7d&team=growth"]))

    # The session page has no range row, but its menu keeps the range too.
    Geared.Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => "#{System.os_time(:nanosecond) - 3_600_000_000_000}",
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    %{"key" => "session.id", "value" => %{"stringValue" => "s1"}},
                    %{"key" => "model", "value" => %{"stringValue" => "claude-opus-5-5"}},
                    %{"key" => "cost_usd", "value" => %{"stringValue" => "1.0"}}
                  ]
                }
              ]
            }
          ]
        }
      ]
    })

    {:ok, session, _} = live(conn, ~p"/sessions/s1?range=7d")
    assert has_element?(session, ~s(#nav-link-adoption[href="/adoption?range=7d"]))
  end

  test "an admin sees every branch with its pages, and the branch of the page is open", %{
    conn: conn
  } do
    {:ok, view, _} = live(admin(conn), ~p"/spend")

    for {group, pages} <- @groups,
        page <- pages,
        do: assert(has_element?(view, "#nav-#{group}-pages #nav-link-#{page}"))

    for page <- ~w(home delivery), do: assert(has_element?(view, "#nav-top #nav-link-#{page}"))

    # The pages of a branch are in the order of the vision.
    labels =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#nav-improve-pages > li")
      |> LazyHTML.attribute("data-nav-label")

    assert labels == ~w(practices toolset permissions changes)

    assert has_element?(
             view,
             "#nav-cost-toggle[aria-current=true][aria-expanded=true][aria-controls=nav-cost-pages]"
           )

    refute has_element?(view, "#nav-people-toggle[aria-current]")

    # Only the other branches can close.
    assert has_element?(view, "#nav-cost[data-current]")
    refute has_element?(view, "#nav-people[data-current]")
    assert has_element?(view, "#nav-closed-rules", ~s([id="nav-people"]))
    refute has_element?(view, "#nav-closed-rules", ~s([id="nav-cost"]))

    assert has_element?(view, "#nav-cost-pages #nav-link-spend[aria-current=page]")
    refute has_element?(view, "#nav-link-context[aria-current]")
    refute has_element?(view, "#nav-drill")
    assert has_element?(view, "#nav-menu-button[aria-controls=sidebar]")
    assert has_element?(view, "#page #range-row")

    for id <- ~w(current-user log-out theme-toggle),
        do: assert(has_element?(view, "#sidebar ##{id}"))
  end

  test "a visitor who is not logged in sees no sidebar", %{conn: conn} do
    # With a person, Geared no longer runs open (`Geared.Accounts.Scope.open/0`).
    user_fixture()
    {:ok, view, _} = live(conn, ~p"/users/log-in")

    refute has_element?(view, "#sidebar")
    refute has_element?(view, "#nav-menu-button")
  end

  test "a lead sees the practices page but not the admin pages", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture(role: "lead")), ~p"/practices")

    assert has_element?(view, "#nav-improve-toggle[aria-current=true]")
    assert has_element?(view, "#nav-improve-pages #nav-link-practices[aria-current=page]")
    assert has_element?(view, "#nav-workspace-pages #nav-link-setup")
    assert has_element?(view, "#nav-workspace-pages #nav-link-data-health")
    refute has_element?(view, "#nav-link-settings")
    refute has_element?(view, "#nav-link-admin")
  end

  test "a member does not see the lead and admin pages", %{conn: conn} do
    {:ok, view, _} = live(log_in_user(conn, user_fixture()), ~p"/changes")

    # The changes page has no range, so it names its path.
    assert has_element?(view, "#nav-improve-toggle[aria-current=true]")
    assert has_element?(view, "#nav-improve-pages #nav-link-changes[aria-current=page]")
    assert has_element?(view, "#nav-improve-pages #nav-link-permissions")
    refute has_element?(view, "#nav-link-practices")
    refute has_element?(view, "#nav-link-admin")
    refute has_element?(view, "#nav-link-settings")
    refute has_element?(view, "#range-row")

    assert has_element?(view, "#nav-workspace-toggle[aria-controls=nav-workspace-pages]")
    assert has_element?(view, "#nav-workspace-pages #nav-link-setup")
    assert has_element?(view, "#nav-workspace-pages #nav-link-data-health")
  end

  test "a drill page shows as a child of the page above it", %{conn: conn} do
    conn = admin(conn)
    Geared.Ingest.ingest("logs", otlp("claude_logs"))

    for {path, group, parent, label} <- [
          {~p"/people/#{"ana@acme.dev"}", "people", "adoption", "ana"},
          {~p"/sessions/00000000-0000-4000-8000-000000000001", "people", "sessions", "00000000"},
          {~p"/tool-failures", "improve", "toolset", "Tool failures"},
          {~p"/waste", "cost", "token cost", "Waste"},
          {~p"/labels", "people", "attention", "Labels"}
        ] do
      {:ok, view, _} = live(conn, path)

      assert has_element?(view, "#nav-#{group}-toggle[aria-current=true][aria-expanded=true]")

      assert has_element?(
               view,
               "#nav-#{group}-pages li[data-nav-label=\"#{parent}\"] #nav-drill[aria-current=page]",
               label
             )

      refute has_element?(view, "#nav-link-#{parent}[aria-current]")
    end

    # Labels is a drill page, never an entry of its own.
    {:ok, view, _} = live(conn, ~p"/attention")
    refute has_element?(view, "#nav-link-labels")
    refute has_element?(view, "#nav-drill")
  end

  test "home and delivery are leaves above the groups, with icons for the collapsed sidebar", %{
    conn: conn
  } do
    {:ok, view, _} = live(admin(conn), ~p"/")

    assert has_element?(
             view,
             ~s(#nav-top li[data-nav-label=home] #nav-link-home[aria-current=page])
           )

    assert has_element?(view, "#nav-link-home .hero-home")
    assert has_element?(view, "#nav-link-delivery .hero-rocket-launch")
    refute has_element?(view, "#nav-top [data-nav-branch]")
    refute has_element?(view, "#nav-tree [aria-current=true]")
    refute has_element?(view, "#nav-tree #nav-link-home")
    refute has_element?(view, "#nav-tree #nav-link-delivery")

    {:ok, view, _} = live(admin(conn), ~p"/delivery")
    assert has_element?(view, "#nav-top #nav-link-delivery[aria-current=page]")
    refute has_element?(view, "#nav-link-home[aria-current]")
    refute has_element?(view, "#nav-tree [aria-current=true]")
  end

  test "a workspace page opens the workspace branch", %{conn: conn} do
    {:ok, view, _} = live(admin(conn), ~p"/data-health")

    assert has_element?(view, "#nav-workspace-toggle[aria-current=true]")
    assert has_element?(view, "#nav-link-data-health[aria-current=page]")
    refute has_element?(view, "#nav-people-toggle[aria-current]")
  end
end
