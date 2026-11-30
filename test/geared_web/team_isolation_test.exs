defmodule GearedWeb.TeamIsolationTest do
  @moduledoc """
  Two teams send data with their own ingest tokens. Each body claims the
  other team in `team.name`. Each lead reads only their own team.
  """

  use GearedWeb.ConnCase, async: true, group: :pull_requests

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
  import Ecto.Query, only: [from: 2]
  alias Geared.{Accounts, Repo}
  alias Geared.Outcomes.PullRequest

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}

  defp send_session(token, claimed_team, session, email, number) do
    at = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -3600), :nanosecond)}"
    common = [attr("session.id", session), attr("user.email", email)]

    logs = %{
      "resourceLogs" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", claimed_team)]},
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => at,
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++ [attr("request_id", "r-#{session}"), attr("cost_usd", "5")]
                }
              ]
            }
          ]
        }
      ]
    }

    hook = %{
      "session_id" => session,
      "tool_use_id" => "t-#{session}",
      "tool_input" => %{"command" => "gh pr create --fill"},
      "tool_response" => %{"stdout" => "https://github.com/acme/#{claimed_team}/pull/#{number}"}
    }

    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> post(~p"/v1/logs", Jason.encode!(logs))
    |> json_response(200)

    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-geared-agent", "claude_code")
    |> put_req_header("x-geared-team", claimed_team)
    |> post(~p"/v1/hooks", Jason.encode!(hook))
    |> json_response(200)

    now = DateTime.utc_now(:second)

    Repo.insert!(%PullRequest{
      url: "https://github.com/acme/#{claimed_team}/pull/#{number}",
      repo: "acme/#{claimed_team}",
      number: number,
      state: "merged",
      additions: 10,
      opened_at: DateTime.add(now, -7200),
      merged_at: DateTime.add(now, -600),
      closed_at: DateTime.add(now, -600),
      synced_at: now
    })
  end

  setup do
    {:ok, web_token, _} = Accounts.create_ingest_token(team_fixture("web"), %{name: "web"})
    {:ok, api_token, _} = Accounts.create_ingest_token(team_fixture("api"), %{name: "api"})

    # Each token claims the other team in the body and in the hook header.
    send_session(web_token, "api", "websess1", "wendy@acme.com", 1)
    send_session(api_token, "web", "apisess1", "arno@acme.com", 2)
    send_session(web_token, "web", "walsess1", "wally@acme.com", 3)

    %{
      web_token: web_token,
      web_lead: user_fixture(role: "lead", teams: ["web"]),
      api_lead: user_fixture(role: "lead", teams: ["api"]),
      member: user_fixture(email: "wendy@acme.com", role: "member", teams: ["web"])
    }
  end

  @pages ~w(/ /usage /people /permissions /configs /context /skills /outcomes /delivery /setup
            /changes /people/wendy@acme.com /sessions/websess1)

  test "every page renders for a lead and a member without the data of the other team", ctx do
    for user <- [ctx.web_lead, ctx.member], page <- @pages do
      conn = log_in_user(build_conn(), user)

      # A member who opens /people goes to their own person page.
      {:ok, view, _} =
        case live(conn, page) do
          {:error, {:live_redirect, _}} = redirect -> follow_redirect(redirect, conn)
          opened -> opened
        end

      html = render(view)
      refute html =~ "arno", "#{user.role} sees arno on #{page}"
      refute html =~ "apisess1", "#{user.role} sees apisess1 on #{page}"
      refute html =~ "acme/web#2", "#{user.role} sees the api pull request on #{page}"
    end
  end

  test "a member reads only their own person and session data", %{member: member} do
    conn = log_in_user(build_conn(), member)

    assert {:error, {:live_redirect, %{to: "/people/wendy%40acme.com"}}} = live(conn, ~p"/people")

    {:ok, overview, _} = live(conn, ~p"/")
    assert has_element?(overview, "#by-team td", "web")

    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people/wally@acme.com")
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/sessions/walsess1")
    assert {:ok, _, _} = live(conn, ~p"/sessions/websess1")
  end

  test "the idle seat list shows only the people that the viewer may read", ctx do
    {:ok, _} = Geared.Seats.save(%{"claude_code" => "5"})
    old = "#{DateTime.to_unix(DateTime.add(DateTime.utc_now(), -40 * 86_400), :nanosecond)}"

    for {team, session, email} <- [
          {"web", "wold", "wally@acme.com"},
          {"api", "aold", "arno@acme.com"}
        ] do
      Geared.Ingest.ingest(
        "logs",
        %{
          "resourceLogs" => [
            %{
              "scopeLogs" => [
                %{
                  "logRecords" => [
                    %{
                      "timeUnixNano" => old,
                      "body" => %{"stringValue" => "claude_code.user_prompt"},
                      "attributes" => [attr("session.id", session), attr("user.email", email)]
                    }
                  ]
                }
              ]
            }
          ]
        },
        team
      )
    end

    # wally and arno last used Claude Code 40 days ago, in the old sessions only.
    Repo.delete_all(
      from e in Geared.Activity.Event, where: e.session_id in ["walsess1", "apisess1"]
    )

    {:ok, lead, _} = live(log_in_user(build_conn(), ctx.web_lead), ~p"/people")
    assert has_element?(lead, "#idle-seats", "wally@acme.com")
    refute has_element?(lead, "#idle-seats", "arno")

    # A member does not open the people page, so they see no seat list.
    assert {:error, {:live_redirect, _}} =
             live(log_in_user(build_conn(), ctx.member), ~p"/people")
  end

  test "one row with a foreign session ID does not open that session", ctx do
    # The member sends a row with the session ID of a teammate. The web
    # token also sends a row with the session ID of the api team.
    send_session(ctx.web_token, "web", "walsess1", "wendy@acme.com", 4)
    send_session(ctx.web_token, "web", "apisess1", "wendy@acme.com", 5)

    member = log_in_user(build_conn(), ctx.member)
    assert {:error, {:live_redirect, %{to: "/"}}} = live(member, ~p"/sessions/walsess1")

    lead = log_in_user(build_conn(), ctx.web_lead)
    assert {:error, {:live_redirect, %{to: "/"}}} = live(lead, ~p"/sessions/apisess1")
  end

  for {lead, own, other} <- [
        {:web_lead, {"web", "wendy", "websess1", "acme/api#1"},
         {"api", "arno", "apisess1", "acme/web#2"}},
        {:api_lead, {"api", "arno", "apisess1", "acme/web#2"},
         {"web", "wendy", "websess1", "acme/api#1"}}
      ] do
    test "#{lead} reads only their own team", %{unquote(lead) => lead} do
      {own_team, own_person, own_session, own_pr} = unquote(Macro.escape(own))
      {other_team, other_person, other_session, other_pr} = unquote(Macro.escape(other))
      conn = log_in_user(build_conn(), lead)

      # Overview: the own team is in the team table, the other team is not.
      {:ok, overview, _} = live(conn, ~p"/")
      assert has_element?(overview, "#by-team td", own_team)
      refute has_element?(overview, "#by-team td", other_team)
      refute has_element?(overview, "#filters", other_team)

      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/?team=#{other_team}")
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/usage?team=#{other_team}")

      # People: only the own person.
      {:ok, people, _} = live(conn, ~p"/people")
      assert has_element?(people, "#people", own_person)
      refute has_element?(people, "#people", other_person)
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/people?team=#{other_team}")

      # Person pages: the own person shows their session and pull request.
      # The other person shows neither.
      {:ok, own_page, _} = live(conn, ~p"/people/#{own_person <> "@acme.com"}")
      assert has_element?(own_page, "#recent", own_session)
      assert has_element?(own_page, "#prs", own_pr)

      {:ok, other_page, _} = live(conn, ~p"/people/#{other_person <> "@acme.com"}")
      refute has_element?(other_page, "#recent", other_session)
      refute has_element?(other_page, "#prs", other_pr)

      # Session pages.
      assert {:ok, _, _} = live(conn, ~p"/sessions/#{own_session}")
      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/sessions/#{other_session}")
    end
  end

  describe "changes" do
    setup do
      admin = %Geared.Accounts.Scope{role: "admin", teams: :all}
      at = NaiveDateTime.add(NaiveDateTime.utc_now(), -3600)

      {:ok, api} =
        Geared.Annotations.create(admin, %{
          "local_at" => at,
          "title" => "Api secret",
          "team" => "api"
        })

      %{api_change: api, at: at}
    end

    test "a lead does not see a change of another team on any page", ctx do
      conn = log_in_user(build_conn(), ctx.web_lead)

      for page <- ["/changes", "/changes?id=#{ctx.api_change.id}", "/usage"] do
        {:ok, view, _} = live(conn, page)
        refute render(view) =~ "Api secret", "the web lead sees the api change on #{page}"
      end

      {:ok, view, _} = live(conn, ~p"/usage")
      refute has_element?(view, "#chart-cost .marker")
    end

    test "a lead cannot add a change for another team or remove one", ctx do
      conn = log_in_user(build_conn(), ctx.web_lead)
      {:ok, view, _} = live(conn, ~p"/changes")

      refute has_element?(view, "#annotation_team option[value=api]")
      refute has_element?(view, "#annotation_team option[value='']")

      # A forged submit with a team outside the select.
      render_submit(view, "save", %{
        "annotation" => %{"local_at" => ctx.at, "title" => "Forged", "team" => "api"}
      })

      render_click(view, "delete", %{"id" => "#{ctx.api_change.id}"})

      titles = Repo.all(Geared.Annotations.Annotation) |> Enum.map(& &1.title)
      assert titles == ["Api secret"]
    end

    test "a member reads changes and has no form", ctx do
      conn = log_in_user(build_conn(), ctx.member)

      {:ok, view, _} = live(conn, ~p"/changes")
      refute has_element?(view, "#annotation-form")
      refute render(view) =~ "Api secret"
    end
  end
end
