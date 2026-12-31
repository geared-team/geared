defmodule GearedWeb.PeopleFirstTest do
  @moduledoc """
  Access does not depend on teams. Admins and leads see every person. A
  member sees the org totals and only their own person and sessions. The
  team filter and the team breakdowns show only when the org uses teams.
  """

  use GearedWeb.ConnCase, async: true, group: :shared_keys

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  import Ecto.Query, only: [from: 2]
  alias Geared.{Accounts, Repo}
  alias Geared.Accounts.IngestToken
  alias Geared.Activity.Event
  alias Geared.Outcomes.PullRequest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp logs(session, email, claimed_team) do
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"

    %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => for(t <- [claimed_team], t, do: attr("team.name", t))},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => at,
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" => [
                    attr("session.id", session),
                    attr("user.email", email),
                    attr("request_id", "r-#{session}"),
                    attr("cost_usd", "5")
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
    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> post(~p"/v1/logs", JSON.encode!(body))
  end

  # A merged pull request of `session`, linked through the hook.
  defp merged(token, session, number) do
    hook = %{
      "session_id" => session,
      "tool_use_id" => "t-#{session}",
      "tool_input" => %{"command" => "gh pr create --fill"},
      "tool_response" => %{"stdout" => "https://github.com/acme/app/pull/#{number}"}
    }

    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-geared-agent", "claude_code")
    |> post(~p"/v1/hooks", JSON.encode!(hook))
    |> json_response(200)

    now = DateTime.utc_now(:second)

    Repo.insert!(%PullRequest{
      url: "https://github.com/acme/app/pull/#{number}",
      repo: "acme/app",
      number: number,
      state: "merged",
      additions: 10,
      opened_at: DateTime.add(now, -7200),
      merged_at: DateTime.add(now, -600),
      closed_at: DateTime.add(now, -600),
      synced_at: now
    })
  end

  defp team_of(session) do
    Repo.one!(
      from e in Event,
        where: e.session_id == ^session,
        select: fragment("?->>'team.name'", e.attributes)
    )
  end

  defp open(conn, page) do
    case live(conn, page) do
      {:error, {:live_redirect, _}} = redirect -> follow_redirect(redirect, conn)
      opened -> opened
    end
  end

  # The pages with a team filter. /waste needs a kind and /practices a lead.
  @pages ~w(/ /spend /adoption /sessions /permissions /practices /context
            /toolset /toolset?kind=mcp /toolset?kind=skill /toolset?kind=subagent /tool-failures /delivery /attention /changes /data-health
            /waste?kind=no_commit)

  describe "an org without teams" do
    setup do
      {:ok, token, _} = Accounts.create_ingest_token(nil, %{name: "org"})

      for {{session, email}, number} <-
            Enum.with_index(
              [
                {"wsess", "wendy@acme.com"},
                {"asess", "arno@acme.com"},
                {"lsess", "wally@acme.com"}
              ],
              1
            ) do
        assert post_logs(token, logs(session, email, nil)).status == 200
        merged(token, session, number)
      end

      %{
        admin: user_fixture(role: "admin"),
        lead: user_fixture(role: "lead"),
        member: user_fixture(email: "wendy@acme.com", role: "member")
      }
    end

    test "every page with a team filter works and shows no team filter and no By team", ctx do
      refute Accounts.teams?()
      conn = log_in_user(build_conn(), ctx.lead)

      for page <- @pages do
        {:ok, view, _} = live(conn, page)
        refute has_element?(view, "#team-filter"), "#{page} shows the team filter"
        refute has_element?(view, "#by-team"), "#{page} shows By team"
        refute has_element?(view, "#split-team"), "#{page} shows the token cost by team"
      end
    end

    test "a lead sees every person, their sessions and their pages", %{lead: lead} do
      conn = log_in_user(build_conn(), lead)

      {:ok, people, _} = live(conn, ~p"/adoption")

      for person <- ~w(wendy arno wally),
          do: assert(has_element?(people, "#person-numbers", person))

      {:ok, page, _} = live(conn, ~p"/people/arno@acme.com")
      assert has_element?(page, ~s(#recent a[href^="/sessions/asess"]))
      assert has_element?(page, "#who-can-see", "Admins and leads can see this page.")
      assert {:ok, _, _} = live(conn, ~p"/sessions/asess")
    end

    test "a member sees the org totals and only their own person", %{member: member} do
      conn = log_in_user(build_conn(), member)

      {:ok, home, _} = live(conn, ~p"/")
      assert has_element?(home, "#total-spend-value", "$15.00")

      for page <- @pages -- ["/practices"] do
        {:ok, view, _} = open(conn, page)
        html = render(view)

        for other <- ~w(arno wally asess lsess),
            do: refute(html =~ other, "the member sees #{other} on #{page}")
      end

      assert {:error, {:live_redirect, %{to: "/people/wendy%40acme.com"}}} =
               live(conn, ~p"/adoption")

      {:ok, own, _} = live(conn, ~p"/people/wendy@acme.com")
      assert has_element?(own, "#who-can-see", "You, the admins and the leads")

      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/arno@acme.com")
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/sessions/asess")
      assert {:ok, _, _} = live(conn, ~p"/sessions/wsess")
    end

    test "a team param of an old link is ignored", %{lead: lead} do
      {:ok, view, _} = live(log_in_user(build_conn(), lead), ~p"/?team=pilot")
      assert has_element?(view, "#total-spend-value", "$15.00")
      refute has_element?(view, "#filters")
    end
  end

  describe "an org with teams" do
    setup do
      {:ok, web, _} = Accounts.create_ingest_token(team_fixture("web"), %{name: "web"})
      {:ok, api, _} = Accounts.create_ingest_token(team_fixture("api"), %{name: "api"})
      assert post_logs(web, logs("wsess", "wendy@acme.com", "api")).status == 200
      assert post_logs(api, logs("asess", "arno@acme.com", "web")).status == 200
      %{lead: user_fixture(role: "lead")}
    end

    test "the token team wins, and the team filter and By team show", %{lead: lead} do
      assert {team_of("wsess"), team_of("asess")} == {"web", "api"}
      assert Accounts.teams?()

      conn = log_in_user(build_conn(), lead)
      {:ok, home, _} = live(conn, ~p"/")
      assert has_element?(home, "#team-web")
      assert has_element?(home, "#by-team td", "api")

      {:ok, filtered, _} = live(conn, ~p"/?team=web")
      assert has_element?(filtered, "#total-spend-value", "$5.00")

      {:ok, people, _} = live(conn, ~p"/adoption")
      assert has_element?(people, "#team-filter")
      assert has_element?(people, "#teams-timeline")
    end
  end

  describe "a token of the old setup page" do
    # The old setup page made a team for each token. These rows are the
    # state of production before the migration that makes teams optional.
    setup do
      now = DateTime.utc_now(:second)

      {1, [%{id: team_id}]} =
        Repo.insert_all("teams", [%{name: "pilot", inserted_at: now, updated_at: now}],
          returning: [:id]
        )

      token = "gt_old_setup_token"

      Repo.insert_all("ingest_tokens", [
        %{
          team_id: team_id,
          name: "setup",
          token_hash: IngestToken.hash(token),
          inserted_at: now,
          updated_at: now
        }
      ])

      %{token: token, team: Accounts.get_team!(team_id), admin: user_fixture(role: "admin")}
    end

    test "still ingests into its team and does not turn the team views on", ctx do
      assert post_logs(ctx.token, logs("s1", "george@acme.com", nil)).status == 200
      assert team_of("s1") == "pilot"
      refute Accounts.teams?()

      {:ok, home, _} = live(log_in_user(build_conn(), ctx.admin), ~p"/")
      assert has_element?(home, "#total-spend-value", "$5.00")
      refute has_element?(home, "#team-filter")
      refute has_element?(home, "#by-team")
    end

    test "a person in the team turns the team views on", ctx do
      Accounts.add_member(ctx.admin, ctx.team)
      assert Accounts.teams?()

      Accounts.remove_member(ctx.admin, ctx.team)
      refute Accounts.teams?()
    end

    test "keeps working after the admin removes its team", ctx do
      conn = log_in_user(build_conn(), ctx.admin)
      {:ok, admin, _} = live(conn, ~p"/admin")
      assert has_element?(admin, "#team-#{ctx.team.id}-unused")

      admin |> element("#team-#{ctx.team.id} button", "Remove") |> render_click()
      assert Accounts.list_teams() == []
      admin |> element("#admin-tab-rollout") |> render_click()
      assert has_element?(admin, "#token-#{hd(Accounts.list_ingest_tokens()).id}", "active")

      assert post_logs(ctx.token, logs("s2", "george@acme.com", nil)).status == 200
      assert team_of("s2") == nil
    end
  end
end
