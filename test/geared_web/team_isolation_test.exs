defmodule GearedWeb.TeamIsolationTest do
  @moduledoc """
  Two teams send data with their own ingest tokens. Each body claims the
  other team in `team.name`. Each lead reads only their own team.
  """

  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Geared.AccountsFixtures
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

    %{
      web_lead: user_fixture(role: "lead", teams: ["web"]),
      api_lead: user_fixture(role: "lead", teams: ["api"])
    }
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
end
