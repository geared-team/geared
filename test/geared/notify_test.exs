defmodule Geared.NotifyTest do
  # Changes the global time zone in one test.
  use GearedWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Geared.{Ingest, Notify}
  alias Geared.Notify.Slack

  @webhook "https://hooks.slack.com/services/T000/B000/secret"

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a priced request and, when given, a human prompt
  # and a turn that ends with the Stop hook `human_seconds` later.
  defp session(id, team, cost, at, human_seconds \\ 0.0) do
    resource = %{"attributes" => [attr("team.name", team)]}
    common = [attr("session.id", id), attr("user.email", "#{id}@acme.com")]

    Ingest.ingest("logs", %{
      "resourceLogs" => [
        %{
          "resource" => resource,
          "scopeLogs" => [
            %{
              "logRecords" => [
                %{
                  "timeUnixNano" => nanos(at),
                  "body" => %{"stringValue" => "claude_code.api_request"},
                  "attributes" =>
                    common ++ [attr("request_id", "r-#{id}"), attr("cost_usd", "#{cost}")]
                }
              ]
            }
          ]
        }
      ]
    })

    if human_seconds > 0 do
      Ingest.ingest("logs", %{
        "resourceLogs" => [
          %{
            "resource" => resource,
            "scopeLogs" => [
              %{
                "logRecords" => [
                  %{
                    "timeUnixNano" => nanos(at),
                    "body" => %{"stringValue" => "claude_code.user_prompt"},
                    "attributes" => common ++ [attr("prompt_length", "40")]
                  }
                ]
              }
            ]
          }
        ]
      })

      Ingest.hook(%{"session_id" => id, "hook_event_name" => "Stop"}, %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(at) + trunc(human_seconds)}"
      })
    end
  end

  defp agent_time(id, at, seconds) do
    point = %{
      "timeUnixNano" => nanos(at),
      "asDouble" => seconds,
      "attributes" => [
        attr("session.id", id),
        attr("user.email", "#{id}@acme.com"),
        attr("type", "cli")
      ]
    }

    metric = %{
      "name" => "claude_code.active_time.total",
      "sum" => %{"aggregationTemporality" => 1, "dataPoints" => [point]}
    }

    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "resource" => %{"attributes" => [attr("team.name", "platform")]},
          "scopeMetrics" => [%{"metrics" => [metric]}]
        }
      ]
    })
  end

  defp merged_pr(session, number, merged_at, deletions \\ nil) do
    url = "https://github.com/acme/api/pull/#{number}"

    Ingest.hook(
      %{
        "session_id" => session,
        "tool_use_id" => "t-#{session}-#{number}",
        "tool_input" => %{"command" => "gh pr create --fill"},
        "tool_response" => %{"stdout" => url}
      },
      %{"x-geared-agent" => "claude_code"}
    )

    Geared.Fixtures.pull_request!(%{
      url: url,
      repo: "acme/api",
      number: number,
      state: "merged",
      opened_at: DateTime.add(merged_at, -3600, :second) |> DateTime.truncate(:second),
      merged_at: DateTime.truncate(merged_at, :second),
      closed_at: DateTime.truncate(merged_at, :second),
      synced_at: DateTime.utc_now(:second),
      additions: 10,
      deletions: deletions,
      commits_after_open: 0
    })
  end

  defp setting(attrs) do
    {:ok, setting} = Notify.save_setting(attrs)
    setting
  end

  defp alerts(messages), do: Enum.filter(messages, &(&1.kind == "budget"))
  defp keys(messages), do: Enum.map(messages, &Map.take(&1, [:kind, :team, :period, :threshold]))
  defp texts(messages), do: Enum.map(messages, & &1.payload.text)
  defp record_all(messages, result, now), do: Enum.each(messages, &Notify.record(&1, result, now))

  describe "due messages" do
    test "80% and 100% each fire once a month, and a sent message is not due again" do
      setting(%{"team" => "platform", "budget_usd" => "100", "slack_webhook" => @webhook})
      now = ~U[2026-11-20 12:00:00Z]
      session("a", "platform", 85.0, ~U[2026-11-20 10:00:00Z])
      session("other", "data", 500.0, ~U[2026-11-20 10:00:00Z])

      due = Notify.due(now)
      assert [digest] = Enum.filter(due, &(&1.kind == "digest"))
      assert digest.payload.text =~ "Geared weekly digest: platform"
      assert [%{threshold: 80, webhook: @webhook} = alert] = alerts(due)

      assert alert.payload.text =~
               "Team platform used $85.00 of the $100.00 token budget for 2026-11"

      # The state is in Postgres, so a restarted scheduler finds nothing to send.
      record_all(due, :sent, now)
      assert Notify.due(DateTime.add(now, 300)) == []

      session("b", "platform", 20.0, ~U[2026-11-20 12:30:00Z])
      assert [%{threshold: 100} = alert] = Notify.due(~U[2026-11-20 13:00:00Z])
      assert alert.payload.text =~ "The 100% limit"
      record_all([alert], :sent, now)

      # A new month starts from zero spend.
      session("c", "platform", 90.0, ~U[2026-12-02 10:00:00Z])
      assert [alert] = alerts(Notify.due(~U[2026-12-02 12:00:00Z]))
      assert alert.payload.text =~ "$90.00 of the $100.00 token budget for 2026-12"
      assert alert.threshold == 80
    end

    test "the budget for all teams counts all token cost, and a team without a webhook uses the global one" do
      global = setting(%{"team" => "", "budget_usd" => "50", "slack_webhook" => @webhook})
      setting(%{"team" => "data", "budget_usd" => "10"})
      session("a", "platform", 30.0, ~U[2026-11-20 10:00:00Z])
      session("b", "data", 30.0, ~U[2026-11-20 10:00:00Z])

      alerts = alerts(Notify.due(~U[2026-11-20 12:00:00Z]))

      assert Enum.count(texts(alerts), &(&1 =~ "The org used $60.00")) == 2
      assert Enum.count(texts(alerts), &(&1 =~ "Team data used $30.00")) == 2
      assert length(alerts) == 4
      assert Enum.all?(alerts, &(&1.webhook == @webhook and &1.setting.id == global.id))
    end

    test "the alerts of teams of one person go to the webhook of the team, else to the webhook for all teams" do
      now = ~U[2026-11-20 12:00:00Z]
      setting(%{"team" => "", "budget_usd" => "20", "slack_webhook" => @webhook})
      setting(%{"team" => "data", "budget_usd" => "10"})
      setting(%{"team" => "ops", "budget_usd" => "10", "slack_webhook" => @webhook <> "ops"})
      session("d1", "data", 11.0, ~U[2026-11-20 10:00:00Z])
      session("o1", "ops", 11.0, ~U[2026-11-20 10:00:00Z])

      alerts = alerts(Notify.due(now))
      assert Enum.count(alerts, &(&1.team == "ops" and &1.webhook == @webhook <> "ops")) == 2
      assert Enum.count(alerts, &(&1.team == "data" and &1.webhook == @webhook)) == 2
      assert Enum.count(alerts, &(is_nil(&1.team) and &1.webhook == @webhook)) == 2
      assert length(alerts) == 6
    end

    test "only an admin opens the settings page with the token cost of each team", %{conn: conn} do
      setting(%{"team" => "data", "budget_usd" => "10"})
      session("d1", "data", 4.0, DateTime.add(DateTime.utc_now(), -60))

      for role <- ~w(lead member) do
        user = Geared.AccountsFixtures.user_fixture(%{role: role, teams: ["data"]})
        assert {:error, {:redirect, %{to: "/"}}} = live(log_in_user(conn, user), ~p"/settings")
      end

      admin = Geared.AccountsFixtures.user_fixture(%{role: "admin"})
      {:ok, view, _} = live(log_in_user(conn, admin), ~p"/settings")
      assert has_element?(view, "#settings", "$4.00")
    end

    test "a failed send is due again, and Retry-After delays the webhook" do
      setting(%{"team" => "platform", "budget_usd" => "10", "slack_webhook" => @webhook})
      session("a", "platform", 9.0, ~U[2026-11-20 10:00:00Z])
      now = ~U[2026-11-20 12:00:00Z]

      due = Notify.due(now)
      assert length(due) == 2
      record_all(due, {:retry, "HTTP 500 rollup_error", nil}, now)
      assert keys(Notify.due(DateTime.add(now, 300))) == keys(due)

      # A 429 stops all messages to the webhook until the time in Retry-After.
      Notify.record(hd(due), {:retry, "HTTP 429", 600}, now)
      assert Notify.due(DateTime.add(now, 300)) == []
      assert [_, _] = Notify.due(DateTime.add(now, 600))
    end

    test "a webhook that Slack refuses gets nothing until it changes" do
      setting(%{"team" => "", "budget_usd" => "10", "slack_webhook" => @webhook})
      setting(%{"team" => "data", "budget_usd" => "10"})
      session("a", "data", 11.0, ~U[2026-11-20 10:00:00Z])
      now = ~U[2026-11-20 12:00:00Z]

      [first | _] = Notify.due(now)
      Notify.record(first, {:permanent, "HTTP 404 no_service"}, now)

      # The alerts of the team that use the global webhook stop too.
      assert Notify.due(now) == []
      assert Notify.get_setting(nil).slack_error == "HTTP 404 no_service"

      # A later failed send, such as a test digest, keeps the error.
      Notify.record(first, {:retry, "HTTP 500 rollup_error", nil}, now)
      assert Notify.due(now) == []

      # The same webhook saved again changes nothing. A new one clears the error.
      setting(%{"team" => "", "slack_webhook" => ""})
      assert Notify.due(now) == []
      setting(%{"team" => "", "slack_webhook" => @webhook <> "2"})
      assert length(Notify.due(now)) == 5
    end

    test "the month and the digest week are in the dashboard time zone" do
      Application.put_env(:geared, :timezone, "America/Sao_Paulo")
      on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)

      setting(%{"team" => "platform", "budget_usd" => "10", "slack_webhook" => @webhook})

      # 22:00 on Monday 30 November in São Paulo, 01:00 on 1 December in UTC.
      session("a", "platform", 9.0, ~U[2026-12-01 01:00:00Z])
      due = Notify.due(~U[2026-12-01 02:00:00Z])
      assert [alert] = alerts(due)
      assert alert.period == "2026-11"
      assert alert.payload.text =~ "budget for 2026-11"
      assert [%{kind: "digest", period: "2026-11-30"}] = due -- [alert]

      # Monday 23 November, 08:00 and 09:30 in São Paulo.
      week = fn now -> for %{kind: "digest", period: p} <- Notify.due(now), do: p end
      assert week.(~U[2026-11-23 11:00:00Z]) == ["2026-11-16"]
      assert week.(~U[2026-11-23 12:30:00Z]) == ["2026-11-23"]
    end
  end

  test "Slack answers map to sent, retry and permanent" do
    response = fn status, body, headers ->
      Slack.classify(%Req.Response{status: status, body: body, headers: headers})
    end

    assert response.(200, "ok", %{}) == :sent

    # The errors in the Slack docs for incoming webhooks.
    for {status, body} <- [
          {404, "no_service"},
          {404, "channel_not_found"},
          {410, "channel_is_archived"},
          {403, "action_prohibited"},
          {403, "invalid_token"},
          {400, "invalid_token"},
          {404, "no_team"},
          {404, ""}
        ] do
      assert {:permanent, reason} = response.(status, body, %{})
      assert reason =~ "HTTP #{status}"
      assert reason =~ body
    end

    assert response.(429, "rate_limited", %{"retry-after" => ["30"]}) ==
             {:retry, "HTTP 429 rate_limited", 30}

    assert {:retry, _, nil} = response.(429, "", %{})
    assert response.(500, "rollup_error", %{}) == {:retry, "HTTP 500 rollup_error", nil}
    assert {:retry, _, nil} = response.(400, "invalid_payload", %{})
    assert Slack.classify(%Req.TransportError{reason: :timeout}) == {:retry, ":timeout", nil}
  end

  test "the digest leads with the totals of the home page, then the ratios, in plain words",
       %{conn: conn} do
    now = DateTime.utc_now(:second)
    # The data covers the previous 7 days, so the totals have a change.
    session("old", "platform", 1.0, DateTime.add(now, -20 * 86_400))
    session("before", "platform", 20.0, DateTime.add(now, -10 * 86_400), 150.0)
    merged_pr("before", 1, DateTime.add(now, -10 * 86_400 + 3600))
    session("now", "platform", 30.0, DateTime.add(now, -2 * 3600), 300.0)
    merged_pr("now", 2, DateTime.add(now, -3600))
    agent_time("before", DateTime.add(now, -10 * 86_400), 3600.0)
    agent_time("now", DateTime.add(now, -2 * 3600), 5400.0)

    text = "platform" |> Notify.digest() |> Notify.Digest.text()
    [head, findings] = String.split(text, "\n\nWhat to change:\n")

    # One delivery in each period is a low confidence base, so the fall of
    # the changes per human hour is within noise.
    assert head == """
           Geared weekly digest: platform

           The last 7 days, compared with the 7 days before. Token cost uses agent estimates or API list prices. Your actual bill can differ.

           Delivered: 1 (↑ 0%, within noise).
           Token cost: $30.00 (↑ 50%).
           Human time: 0.1 h (↑ 100%).
           Agent time: 1.5 h (↑ 50%).

           Changes per human hour: 12.00 / h (1 interactive change in 0.1 h, ↓ 50%, within noise, Low confidence: 1 change). Token cost per merge: $30.00 ($30.00 for 1 change, ↑ 50%, within noise, Low confidence: 1 change).\
           """

    assert findings =~ "Open the home page: #{GearedWeb.Endpoint.url()}/?range=7d&team=platform"
    refute text =~ ~r/leverage|slip|escape|reverted/i

    # Home shows the same values and changes on its cards.
    {:ok, view, _html} = live(conn, ~p"/?range=7d&team=platform")
    assert has_element?(view, "#total-deliveries-value", "1")
    assert has_element?(view, "#total-spend-value", "$30.00")
    assert has_element?(view, "#total-human_hours-value", "0.1 h")
    assert has_element?(view, "#total-spend-change", "↑ 50%")
    assert has_element?(view, "#total-agent_time-value", "1.5 h")
    assert has_element?(view, "#total-agent_time-change", "↑ 50%")
    assert has_element?(view, "#total-deliveries-leverage", "12.00 / h")
    assert has_element?(view, "#total-deliveries-leverage-change", "↓ 50%, within noise")
    assert has_element?(view, "#total-spend-cost_per_change", "$30.00")

    assert has_element?(
             view,
             "#total-deliveries-leverage-low-confidence",
             "Low confidence: 1 change"
           )
  end

  test "the digest distinguishes missing agent time from a reported zero" do
    now = DateTime.utc_now(:second)
    at = DateTime.add(now, -3600)
    session("now", "platform", 5.0, at)

    assert Notify.Digest.text(Notify.digest(nil, now)) =~ "Agent time: No data."

    agent_time("now", at, 0.0)
    payload = Notify.Digest.slack(Notify.digest(nil, now))
    assert payload.text =~ "Agent time: 0.0 s."

    assert Enum.any?(payload.blocks, fn block ->
             block.type == "section" and block.text.text =~ "*Agent time*: 0.0 s."
           end)
  end

  test "the digest gives the lines merged and warns when the token cost per merge fell with smaller changes" do
    now = DateTime.utc_now(:second)
    session("old", "platform", 1.0, DateTime.add(now, -20 * 86_400))
    session("before", "platform", 100.0, DateTime.add(now, -10 * 86_400))
    session("now", "platform", 10.0, DateTime.add(now, -2 * 3600))

    for n <- 1..10 do
      merged_pr("before", n, DateTime.add(now, -10 * 86_400 + 3600), 190)
      merged_pr("now", 100 + n, DateTime.add(now, -3600), 40)
    end

    text = "platform" |> Notify.digest() |> Notify.Digest.text()

    assert text =~ "Lines merged: 500 lines (↓ 75%)"

    assert text =~
             "The median size fell by 75%, so part of the drop in token cost per merge can come from smaller changes."
  end

  test "without a delivery, the digest says why and has no ratio line" do
    session("now", "platform", 30.0, DateTime.add(DateTime.utc_now(), -2 * 3600), 600.0)

    text = "platform" |> Notify.digest() |> Notify.Digest.text()

    assert text =~ "Delivered: 0"
    refute text =~ GearedWeb.Metrics.name(:leverage)
    assert text =~ "No agent pull request is linked yet."
  end

  test "when the data stops, the digest and Copy as text start with the day and keep its window",
       %{conn: conn} do
    at = DateTime.add(DateTime.utc_now(:second), -7 * 86_400)
    session("quiet", "platform", 5.0, at)
    stopped = "No data since #{Calendar.strftime(DateTime.to_date(at), "%b %-d")}."

    digest = Notify.digest("platform")
    [_title, first, window | _] = digest |> Notify.Digest.text() |> String.split("\n\n")
    assert first == stopped
    assert String.starts_with?(window, "The 7 days to ")

    # The window ends at the newest event, so its spend still counts.
    assert Enum.find(digest.totals, &(&1.name == GearedWeb.Metrics.name(:spend))).value ==
             "$5.00"

    assert [_header, %{type: "section", text: %{text: ^stopped}} | _] =
             Notify.Digest.slack(digest).blocks

    {:ok, view, _html} = live(conn, ~p"/?range=7d&team=platform")
    markdown = view |> element("#home-markdown") |> render() |> LazyHTML.from_fragment()
    [_title, _window, answer | _] = markdown |> LazyHTML.text() |> String.split("\n\n")
    assert String.starts_with?(answer, stopped <> " ")
  end

  test "the Slack payload of a real digest stays in the Block Kit limits" do
    team = String.duplicate("platform-", 25)
    now = DateTime.utc_now()
    session("before", team, 20.0, DateTime.add(now, -10 * 86_400), 3600.0)
    merged_pr("before", 1, DateTime.add(now, -10 * 86_400 + 3600))
    session("now", team, 30.0, DateTime.add(now, -2 * 3600), 7200.0)

    payload = team |> Notify.digest() |> Notify.Digest.slack()

    # The limits in the Slack Block Kit reference.
    assert length(payload.blocks) <= 50
    assert String.length(payload.text) <= 4000

    for block <- payload.blocks do
      case block do
        %{type: "header", text: %{type: "plain_text", text: t}} -> assert String.length(t) <= 150
        %{type: "section", text: %{text: t}} -> assert String.length(t) in 1..3000
        %{type: "context", elements: e} -> assert length(e) <= 10
        %{type: "divider"} -> :ok
      end
    end
  end

  test "the Slack payload has the digest blocks, with links and escaped text" do
    digest = %{
      team: "a&b",
      title: "Geared weekly digest: a&b",
      no_data_since: nil,
      window: "The last 7 days.",
      totals: [%{name: "Token cost", value: "$1.00", change: nil, extra: nil}],
      ratios: [],
      notes: ["x < y"],
      findings: [%{title: "Allow <tool>", detail: "d", url: "http://localhost:4002/permissions"}],
      url: "http://localhost:4002/?range=7d"
    }

    payload = Notify.Digest.slack(digest)
    texts = for %{text: %{text: t}} <- payload.blocks, do: t
    notes = for %{type: "context", elements: [%{text: t}]} <- payload.blocks, do: t

    assert "*Token cost*: $1.00." in texts
    assert "x &lt; y" in notes
    assert "*<http://localhost:4002/permissions|Allow &lt;tool&gt;>*\nd" in texts
    assert payload.text =~ "x < y"
  end

  # One session of `team` with `cost` at 10:00 on each of the `days` days
  # before `day`.
  defp daily_spend(team, cost, day, days) do
    for k <- days..1//-1 do
      at = DateTime.new!(Date.add(day, -k), ~T[10:00:00], "Etc/UTC")
      session("#{team}-#{k}", team, cost, at)
    end
  end

  defp kind(messages, kind), do: Enum.filter(messages, &(&1.kind == kind))

  test "the forecast alert fires once a month, before the token cost passes the budget" do
    setting(%{"team" => "platform", "budget_usd" => "100", "slack_webhook" => @webhook})
    now = ~U[2026-11-20 12:00:00Z]

    # $3.50 a day: $70.00 by 20 November, about $105 by the end of the month.
    daily_spend("platform", 3.5, ~D[2026-11-20], 27)
    session("today", "platform", 3.5, ~U[2026-11-20 10:00:00Z])

    due = Notify.due(now)
    assert alerts(due) == []
    assert [forecast] = kind(due, "forecast")
    assert forecast.period == "2026-11"
    assert forecast.webhook == @webhook

    assert forecast.payload.text =~
             ~r/Forecast alert: Team platform has a projected token cost of \$10\d\.\d\d in 2026-11 .* The budget is \$100\.00\. The token cost so far is \$70\.00\./

    record_all([forecast], :sent, now)
    assert kind(Notify.due(DateTime.add(now, 300)), "forecast") == []
    assert kind(Notify.due(~U[2026-11-25 12:00:00Z]), "forecast") == []
  end

  test "the spike alert fires at most once a day, and not below the minimum" do
    setting(%{"team" => "platform", "slack_webhook" => @webhook})
    setting(%{"team" => "data", "slack_webhook" => @webhook <> "data"})
    now = ~U[2026-11-20 12:00:00Z]

    # Both teams spend 6 times their normal day today. Data spends $30.00,
    # under the minimum of $50.00.
    daily_spend("platform", 10.0, ~D[2026-11-20], 14)
    daily_spend("data", 5.0, ~D[2026-11-20], 14)
    session("p-today", "platform", 60.0, ~U[2026-11-20 10:00:00Z])
    session("d-today", "data", 30.0, ~U[2026-11-20 10:00:00Z])

    assert [spike] = kind(Notify.due(now), "spike")
    assert %{team: "platform", period: "2026-11-20"} = spike

    assert spike.payload.text =~
             "Spike alert: Team platform used $60.00 in tokens today, 2026-11-20. That is 6.0 times the median day of the 14 days before ($10.00)."

    # More spend on the same day sends no second message.
    record_all([spike], :sent, now)
    session("p-later", "platform", 100.0, ~U[2026-11-20 13:00:00Z])
    assert kind(Notify.due(~U[2026-11-20 14:00:00Z]), "spike") == []

    # A normal next day sends nothing either.
    session("p-next", "platform", 10.0, ~U[2026-11-21 10:00:00Z])
    assert kind(Notify.due(~U[2026-11-21 12:00:00Z]), "spike") == []
  end

  # OpenTelemetry tool calls of `agent` in session `id` of `team`: `n`
  # calls a second apart from `at`, the first `failures` of them failed.
  defp tool_calls(team, agent, id, tool, at, n, failures) do
    records =
      for i <- 1..n do
        %{
          "timeUnixNano" => nanos(DateTime.add(at, i)),
          "body" => %{"stringValue" => "#{agent}.tool_result"},
          "attributes" => [
            attr("session.id", id),
            attr("user.email", "#{id}@acme.com"),
            attr("tool_name", tool),
            attr("tool_use_id", "#{id}-#{tool}-#{DateTime.to_unix(at)}-#{i}"),
            attr("success", "#{i > failures}")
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

  # `n` hook notifications of session `id`, a minute apart from `at`.
  defp hook_events(id, at, n) do
    for i <- 1..n do
      Ingest.hook(%{"session_id" => id, "hook_event_name" => "Notification"}, %{
        "x-geared-agent" => "claude_code",
        "x-geared-time" => "#{DateTime.to_unix(DateTime.add(at, i * 60), :millisecond)}"
      })
    end
  end

  test "the tool failure alert gates on calls, failures and the rise, once a day for each team" do
    # The org uses teams, so each team gets its own alert.
    {:ok, _} = Geared.Accounts.create_team(%{name: "platform"})
    setting(%{"team" => "platform", "slack_webhook" => @webhook})
    setting(%{"slack_webhook" => @webhook <> "all"})
    now = ~U[2026-11-20 12:00:00Z]
    before = ~U[2026-11-16 10:00:00Z]
    today = ~U[2026-11-20 09:00:00Z]

    # Bash: 5% of 100 calls before, 40% of 30 calls today.
    tool_calls("platform", "claude_code", "p1", "Bash", before, 100, 5)
    tool_calls("platform", "claude_code", "p2", "Bash", today, 30, 12)
    # Read: 10 calls today, under the 20 calls of the gate.
    tool_calls("platform", "claude_code", "p1", "Read", before, 50, 0)
    tool_calls("platform", "claude_code", "p2", "Read", today, 10, 8)
    # Edit: a rise of 13 points from only 4 failures.
    tool_calls("platform", "claude_code", "p1", "Edit", before, 50, 0)
    tool_calls("platform", "claude_code", "p2", "Edit", today, 30, 4)
    # Grep: 8 failures, but the 40 calls before also failed 25%.
    tool_calls("platform", "claude_code", "p1", "Grep", before, 40, 10)
    tool_calls("platform", "claude_code", "p2", "Grep", today, 25, 8)
    # Data has no webhook of its own, so its alert goes to the one for all
    # teams. WebFetch has no calls before, so it has no jump.
    tool_calls("data", "codex", "d1", "Bash", before, 100, 0)
    tool_calls("data", "codex", "d2", "Bash", today, 20, 20)
    tool_calls("data", "codex", "d2", "WebFetch", today, 40, 40)

    rows = Geared.Analytics.Alerts.tool_failures(%{teams: :all}, now)

    assert for(r <- rows, r.jump, do: {r.team, r.tool}) == [
             {"data", "Bash"},
             {"platform", "Bash"}
           ]

    due = kind(Notify.due(now), "tool_failures")
    assert [%{team: "data", webhook: data_hook}, %{team: "platform", webhook: @webhook} = p] = due
    assert data_hook == @webhook <> "all"
    assert p.period == "2026-11-20"

    assert p.payload.text =~
             "Tool failure alert: Team platform: Bash failed 40% of 30 calls in the last 24 hours, up from 5% of 100 calls in the 7 days before."

    assert p.payload.text =~ "/sessions?range=24h&team=platform&tool_error=Bash"

    # More failures on the same day send no second message.
    record_all(due, :sent, now)
    tool_calls("platform", "claude_code", "p3", "Edit", ~U[2026-11-20 13:00:00Z], 30, 20)
    assert kind(Notify.due(~U[2026-11-20 14:00:00Z]), "tool_failures") == []

    # The jump is still in the window after midnight: no second message.
    assert kind(Notify.due(~U[2026-11-21 00:05:00Z]), "tool_failures") == []
  end

  test "the silence alert fires once for each silence of each source" do
    {:ok, _} = Geared.Accounts.create_team(%{name: "platform"})
    setting(%{"team" => "platform", "slack_webhook" => @webhook})
    now = ~U[2026-11-20 12:00:00Z]
    old = ~U[2026-11-15 18:00:00Z]

    # Claude Code and Codex of platform send OpenTelemetry until 15
    # November. The hook of the Claude Code session sends again yesterday.
    tool_calls("platform", "claude_code", "c1", "Read", old, 60, 0)
    tool_calls("platform", "codex", "x1", "Read", old, 60, 0)
    hook_events("c1", old, 55)
    hook_events("c1", ~U[2026-11-19 09:00:00Z], 1)
    # Data sent only 10 events, under the gate.
    tool_calls("data", "claude_code", "d1", "Read", old, 10, 0)
    setting(%{"team" => "data", "slack_webhook" => @webhook <> "data"})

    due = kind(Notify.due(now), "silence")

    assert [
             %{team: "platform", period: "claude_code otel 2026-11-15T18:01:00Z"} = claude,
             %{team: "platform", period: "codex otel 2026-11-15T18:01:00Z"}
           ] = due

    assert claude.payload.text =~
             "Silence alert: Team platform: Claude Code sent no OpenTelemetry events since 2026-11-15 18:01 UTC, after 60 events in the 7 days before."

    # A silence that goes on sends nothing more.
    record_all(due, :sent, now)
    assert kind(Notify.due(~U[2026-11-21 12:00:00Z]), "silence") == []

    # Claude Code sends again and stops: a new silence. The hook still sends.
    tool_calls("platform", "claude_code", "c2", "Read", ~U[2026-11-21 13:00:00Z], 60, 0)
    hook_events("c1", ~U[2026-11-24 09:00:00Z], 1)

    assert [%{period: "claude_code otel 2026-11-21T13:01:00Z"}] =
             kind(Notify.due(~U[2026-11-25 14:00:00Z]), "silence")
  end

  test "without teams, the alerts are for the org, and old team names do not split them" do
    setting(%{"slack_webhook" => @webhook})
    now = ~U[2026-11-20 12:00:00Z]
    before = ~U[2026-11-16 10:00:00Z]
    today = ~U[2026-11-20 09:00:00Z]

    # Each old token sends 12 Bash calls today, under the 20 calls of the
    # gate. Together they pass it: 12 of 24 failed, up from 0 of 100.
    for team <- ~w(platform data) do
      tool_calls(team, "claude_code", "#{team}-1", "Bash", before, 50, 0)
      tool_calls(team, "claude_code", "#{team}-2", "Bash", today, 12, 6)
    end

    # The two old tokens send 30 OpenTelemetry events each until 15
    # November, under the 50 events of the gate. Together they pass it.
    for team <- ~w(platform data) do
      tool_calls(team, "codex", "#{team}-x", "Read", ~U[2026-11-15 18:00:00Z], 30, 0)
    end

    refute Geared.Accounts.teams?()
    due = Notify.due(now)

    assert [tool] = kind(due, "tool_failures")
    assert %{team: nil, webhook: @webhook} = tool

    assert tool.payload.text =~
             "Tool failure alert: The org: Bash failed 50% of 24 calls in the last 24 hours, up from 0% of 100 calls in the 7 days before."

    assert [silence] = kind(due, "silence")
    assert %{team: nil, period: "codex otel 2026-11-15T18:00:30Z"} = silence
    assert silence.payload.text =~ "Silence alert: The org: Codex sent no OpenTelemetry events"

    # The signals of the home page follow the same rule.
    filters = %{
      teams: :all,
      chosen_teams: nil,
      visible: :all,
      person: nil,
      agent: nil,
      since: DateTime.add(now, -7 * 86_400),
      until: now
    }

    assert [%{id: "tool-none-Bash"}, %{id: "silent-none-codex-otel"}] =
             GearedWeb.Review.alert_signals(filters, %{}, false, now)
             |> Enum.filter(&(&1.id =~ ~r/^(tool|silent)-/))
  end

  test "each budget change is kept, and saving the same budget again is not a change" do
    {:ok, _} = Notify.save_setting(%{"team" => "platform", "budget_usd" => "100"})
    {:ok, setting} = Notify.save_setting(%{"team" => "platform", "budget_usd" => "200"})
    {:ok, _} = Notify.save_setting(%{"team" => "platform", "budget_usd" => "200"})
    {:ok, _} = Notify.delete_setting(setting)

    assert Geared.Repo.query!("SELECT team, budget_usd FROM budget_changes ORDER BY id").rows ==
             [["platform", 100.0], ["platform", 200.0], ["platform", nil]]
  end

  test "a blank webhook keeps the stored one, and the webhook is redacted" do
    {:ok, _setting} = Notify.save_setting(%{"team" => "", "slack_webhook" => @webhook})

    {:ok, setting} =
      Notify.save_setting(%{"team" => "", "budget_usd" => "5", "slack_webhook" => ""})

    assert setting.slack_webhook == @webhook
    assert setting.budget_usd == 5.0
    refute inspect(setting) =~ "secret"
    assert Notify.mask(@webhook) == "hooks.slack.com/…cret"

    assert {:error, changeset} =
             Notify.save_setting(%{"team" => "", "slack_webhook" => "http://example.com/x"})

    assert %{slack_webhook: [_]} = errors_on(changeset)
  end

  defp errors_on(changeset), do: Geared.DataCase.errors_on(changeset)
end
