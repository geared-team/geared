defmodule GearedWeb.AdoptionAccessTest do
  @moduledoc """
  Who sees the names of lapsed and not started people, the stage on the
  person page, the helper list and the access log of a person page.
  """

  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  alias Geared.{Accounts, Ingest}

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  # Human prompts of `email` for `team` on the dates `days` before now.
  defp active(email, team, days) do
    records =
      for d <- days do
        at = DateTime.add(DateTime.utc_now(), -d * 86_400)

        %{
          "timeUnixNano" => "#{DateTime.to_unix(at, :nanosecond)}",
          "body" => %{"stringValue" => "claude_code.user_prompt"},
          "attributes" => [
            attr("session.id", "#{email}-#{d}"),
            attr("user.email", email),
            attr("prompt_length", "40")
          ]
        }
      end

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", team)]},
          "scopeLogs" => [%{"logRecords" => records}]
        }
      ]
    })
  end

  setup do
    # web: Wendy is daily, Lars lapsed, and Nora is on the roster without data.
    active("wendy@acme.com", "web", 1..16)
    active("lars@acme.com", "web", [35])
    # api: Abe lapsed.
    active("abe@acme.com", "api", [40])

    %{
      admin: user_fixture(role: "admin"),
      lead: user_fixture(email: "lea@acme.com", role: "lead", teams: ["web"]),
      api_lead: user_fixture(email: "ali@acme.com", role: "lead", teams: ["api"]),
      wendy: user_fixture(email: "wendy@acme.com", role: "member", teams: ["web"]),
      nora: user_fixture(email: "nora@acme.com", role: "member", teams: ["web"])
    }
  end

  test "every lead and admin sees the names of lapsed and not started people of each team",
       %{admin: admin, lead: lead, api_lead: api_lead, wendy: wendy} do
    for viewer <- [lead, api_lead] do
      {:ok, view, _} = live(log_in_user(build_conn(), viewer), ~p"/adoption")
      assert has_element?(view, "#habit-web", "1")
      assert has_element?(view, "#habit-names-web-lapsed", "lars@acme.com")
      assert has_element?(view, "#habit-names-web-lapsed", "A change of work")
      assert has_element?(view, "#habit-names-web-not_started", "nora@acme.com")
      assert has_element?(view, "#stage-wendy\\@acme\\.com", "Daily")
      assert has_element?(view, "#habit-names-api-lapsed", "abe@acme.com")
    end

    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/adoption")
    assert has_element?(view, "#habit-names-web-lapsed", "lars@acme.com")
    assert has_element?(view, "#habit-names-api-lapsed", "abe@acme.com")

    # Several chosen teams show the names of each, one team only its own.
    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/adoption?team=web,api")
    assert has_element?(view, "#habit-names-web-lapsed", "lars@acme.com")
    assert has_element?(view, "#habit-names-api-lapsed", "abe@acme.com")

    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/adoption?team=api")
    assert has_element?(view, "#habit-names-api-lapsed", "abe@acme.com")
    refute has_element?(view, "#habit-names-web-lapsed")
    refute has_element?(view, "#habit-names-web-not_started")

    # A member goes to their own page.
    assert {:error, {:live_redirect, %{to: "/people/wendy%40acme.com"}}} =
             live(log_in_user(build_conn(), wendy), ~p"/adoption")
  end

  test "without teams, the stages are one row for everyone", %{lead: lead} do
    Geared.Repo.delete_all(Geared.Accounts.Team)
    refute Accounts.teams?()

    {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/adoption")
    refute has_element?(view, "#habit-web")
    assert has_element?(view, "#habit-names-none-lapsed", "abe@acme.com")
    assert has_element?(view, "#habit-names-none-lapsed", "lars@acme.com")
  end

  test "without teams, a page says that it ignores the team of the URL",
       %{admin: admin, lead: lead} do
    Geared.Repo.delete_all(Geared.Accounts.Team)
    refute Accounts.teams?()
    conn = log_in_user(build_conn(), admin)

    for path <- ["/adoption", "/permissions"] do
      {:ok, view, _} = live(conn, path <> "?team=growth")
      assert has_element?(view, "#teams-off", "Teams are off. This page shows the whole org.")

      assert has_element?(
               view,
               "#teams-off-admin[href='/admin#data-teams']",
               "Create teams on the Admin page."
             )

      {:ok, view, _} = live(conn, path)
      refute has_element?(view, "#teams-off")
    end

    # Only a viewer who can open the Admin page gets the link.
    {:ok, view, _} = live(log_in_user(build_conn(), lead), "/adoption?team=growth")
    assert has_element?(view, "#teams-off", "Teams are off.")
    refute has_element?(view, "#teams-off-admin")

    # With teams, the team filter applies and the page shows no notice.
    team_fixture("web")
    {:ok, view, _} = live(conn, "/adoption?team=web")
    refute has_element?(view, "#teams-off")
  end

  test "the person page opens with the stage and the practices", %{wendy: wendy} do
    {:ok, view, _} = live(log_in_user(build_conn(), wendy), ~p"/people/wendy@acme.com?outcomes=1")
    assert has_element?(view, "#stage-label", "Daily")
    assert has_element?(view, "#stage-spark")
    # The prompts carry no permission mode.
    assert has_element?(view, "#practice-plan", "Not collected for you")
    assert has_element?(view, "#coaching + div > #trim")
  end

  test "the page of a person who stopped says so and keeps the stage that they left",
       %{admin: admin} do
    # Data from 70 days ago, so the window before has data. Abe worked 40
    # to 42 days ago and then stopped.
    active("old@acme.com", "api", [70])
    active("abe@acme.com", "api", [41, 42])

    {:ok, view, _} = live(log_in_user(build_conn(), admin), ~p"/people/abe@acme.com?range=30d")
    assert has_element?(view, "#answer-text", "No data since")
    assert has_element?(view, "#stage-label", "Lapsed")
    assert has_element?(view, "#stage-change")
  end

  test "only the person changes the practices that they offer help with",
       %{admin: admin, lead: lead, wendy: wendy} do
    {:ok, own, _} = live(log_in_user(build_conn(), wendy), ~p"/people/wendy@acme.com?outcomes=1")
    own |> element("#help-plan") |> render_click()
    assert has_element?(own, "#help-plan", "You offer help")

    # A lead sees no buttons, and the event changes nothing for anyone.
    {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/people/wendy@acme.com?outcomes=1")
    refute has_element?(view, "#help-plan")
    render_click(view, "help", %{"practice" => "plan"})
    render_click(view, "help", %{"practice" => "mcp"})
    assert Accounts.helpers(:all) == %{"plan" => ["wendy@acme.com"]}

    {:ok, people, _} = live(log_in_user(build_conn(), lead), ~p"/adoption")
    assert has_element?(people, "#helpers-plan", "wendy@acme.com")
    assert has_element?(people, "#helpers-mcp", "Nobody yet")

    # The list follows the chosen teams: Wendy is on the web roster only.
    {:ok, people, _} = live(log_in_user(build_conn(), admin), ~p"/adoption?team=web,api")
    assert has_element?(people, "#helpers-plan", "wendy@acme.com")
    {:ok, people, _} = live(log_in_user(build_conn(), admin), ~p"/adoption?team=api")
    assert has_element?(people, "#helpers-plan", "Nobody yet")

    # A second click takes the offer back.
    own |> element("#help-plan") |> render_click()
    assert Accounts.helpers(:all) == %{}
  end

  test "a view by a lead is logged and shown to the person, a view by the person is not",
       %{admin: admin, lead: lead, wendy: wendy} do
    {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/people/wendy@acme.com")
    # A new range patches the page and does not log again.
    render_patch(view, ~p"/people/wendy@acme.com?range=7d")
    refute has_element?(view, "#viewed-by")

    {:ok, own, _} = live(log_in_user(build_conn(), wendy), ~p"/people/wendy@acme.com")

    assert [%{viewer: "lea@acme.com"}] =
             Accounts.page_views("Wendy@acme.com", ~U[2000-01-01 00:00:00Z])

    assert has_element?(own, "#view-0", "lea@acme.com")
    refute has_element?(own, "#view-1")

    # An admin sees the list, and their own view goes into the log.
    {:ok, as_admin, _} = live(log_in_user(build_conn(), admin), ~p"/people/wendy@acme.com")
    assert has_element?(as_admin, "#view-0", "lea@acme.com")

    assert [admin.email, "lea@acme.com"] ==
             Enum.map(
               Accounts.page_views("wendy@acme.com", ~U[2000-01-01 00:00:00Z]),
               & &1.viewer
             )
  end
end
