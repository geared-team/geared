defmodule Geared.NotifyTest do
  # Starts the scheduler and changes the global time zone in some tests.
  use GearedWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Geared.{Ingest, Notify, Repo}
  alias Geared.Notify.Scheduler
  alias Geared.Outcomes.PullRequest

  @webhook "https://hooks.slack.com/services/T000/B000/secret"

  defp attr(k, v), do: %{"key" => k, "value" => %{"stringValue" => v}}
  defp nanos(t), do: "#{DateTime.to_unix(t, :nanosecond)}"

  # One Claude Code session: a priced request and, when given, human active time.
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

    Ingest.ingest("metrics", %{
      "resourceMetrics" => [
        %{
          "resource" => resource,
          "scopeMetrics" => [
            %{
              "metrics" => [
                %{
                  "name" => "claude_code.active_time.total",
                  "sum" => %{
                    "aggregationTemporality" => 1,
                    "dataPoints" => [
                      %{
                        "timeUnixNano" => nanos(at),
                        "asDouble" => human_seconds,
                        "attributes" => common ++ [attr("type", "user")]
                      }
                    ]
                  }
                }
              ]
            }
          ]
        }
      ]
    })
  end

  defp merged_pr(session, number, merged_at) do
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

    Repo.insert!(%PullRequest{
      url: url,
      repo: "acme/api",
      number: number,
      state: "merged",
      opened_at: DateTime.add(merged_at, -3600, :second) |> DateTime.truncate(:second),
      merged_at: DateTime.truncate(merged_at, :second),
      closed_at: DateTime.truncate(merged_at, :second),
      synced_at: DateTime.utc_now(:second),
      additions: 10,
      surviving_lines: 8,
      commits_after_open: 0
    })
  end

  # Every Slack message goes to the test process, as decoded JSON.
  defp stub_slack do
    test = self()

    Req.Test.stub(Notify.Slack, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:slack, conn.request_path, Jason.decode!(body)})
      Req.Test.text(conn, "ok")
    end)
  end

  defp slack_texts do
    receive do
      {:slack, _path, %{"text" => text}} -> [text | slack_texts()]
    after
      0 -> []
    end
  end

  defp alerts(texts), do: Enum.filter(texts, &String.starts_with?(&1, "Budget alert"))

  setup do
    Req.Test.set_req_test_to_shared()
    stub_slack()
    :ok
  end

  describe "budget alerts" do
    test "80% and 100% each fire once a month, also when the run repeats" do
      {:ok, _} =
        Notify.save_setting(%{
          "team" => "platform",
          "budget_usd" => "100",
          "slack_webhook" => @webhook
        })

      now = ~U[2026-11-20 12:00:00Z]
      session("a", "platform", 85.0, ~U[2026-11-20 10:00:00Z])
      session("other", "data", 500.0, ~U[2026-11-20 10:00:00Z])

      assert %{sent: 2, failed: 0} = Notify.run(now)
      texts = slack_texts()
      assert [alert] = alerts(texts)
      assert alert =~ "Team platform spent $85.00 of the $100.00 budget for 2026-11"
      assert alert =~ "The 80% limit"
      assert Enum.any?(texts, &(&1 =~ "Geared weekly digest: platform"))

      # The state is in Postgres, so the next run sends nothing.
      assert %{sent: 0} = Notify.run(DateTime.add(now, 300))
      assert slack_texts() == []

      session("b", "platform", 20.0, ~U[2026-11-20 12:30:00Z])
      assert %{sent: 1} = Notify.run(~U[2026-11-20 13:00:00Z])
      assert [alert] = alerts(slack_texts())
      assert alert =~ "The 100% limit"

      # A new month starts from zero spend.
      session("c", "platform", 90.0, ~U[2026-12-02 10:00:00Z])
      Notify.run(~U[2026-12-02 12:00:00Z])
      assert [alert] = alerts(slack_texts())
      assert alert =~ "$90.00 of the $100.00 budget for 2026-12"
      assert alert =~ "The 80% limit"
    end

    test "the budget for all teams counts all spend, and a team without a webhook uses the global one" do
      {:ok, _} =
        Notify.save_setting(%{"team" => "", "budget_usd" => "50", "slack_webhook" => @webhook})

      {:ok, _} = Notify.save_setting(%{"team" => "data", "budget_usd" => "10"})
      session("a", "platform", 30.0, ~U[2026-11-20 10:00:00Z])
      session("b", "data", 30.0, ~U[2026-11-20 10:00:00Z])

      Notify.run(~U[2026-11-20 12:00:00Z])
      Notify.run(~U[2026-11-20 12:05:00Z])

      alerts = alerts(slack_texts())
      assert Enum.count(alerts, &(&1 =~ "All teams spent $60.00")) == 2
      assert Enum.count(alerts, &(&1 =~ "Team data spent $30.00")) == 2
      assert length(alerts) == 4
    end

    @tag :capture_log
    test "a failed send is tried again on the next run" do
      {:ok, _} =
        Notify.save_setting(%{
          "team" => "platform",
          "budget_usd" => "10",
          "slack_webhook" => @webhook
        })

      session("a", "platform", 9.0, ~U[2026-11-20 10:00:00Z])
      Req.Test.stub(Notify.Slack, &Plug.Conn.send_resp(&1, 500, "error"))
      assert %{sent: 0, failed: 2} = Notify.run(~U[2026-11-20 12:00:00Z])

      stub_slack()
      assert %{sent: 2} = Notify.run(~U[2026-11-20 12:05:00Z])
      assert [_alert] = alerts(slack_texts())
    end

    test "the month and the digest week are in the dashboard time zone" do
      Application.put_env(:geared, :timezone, "America/Sao_Paulo")
      on_exit(fn -> Application.put_env(:geared, :timezone, "Etc/UTC") end)

      {:ok, _} =
        Notify.save_setting(%{
          "team" => "platform",
          "budget_usd" => "10",
          "slack_webhook" => @webhook
        })

      # 22:00 on 30 November in São Paulo, 01:00 on 1 December in UTC.
      session("a", "platform", 9.0, ~U[2026-12-01 01:00:00Z])
      Notify.run(~U[2026-12-01 02:00:00Z])
      assert [alert] = alerts(slack_texts())
      assert alert =~ "budget for 2026-11"

      # Monday 23 November, 08:00 and 09:30 in São Paulo.
      Notify.run(~U[2026-11-23 11:00:00Z])
      Notify.run(~U[2026-11-23 12:30:00Z])

      weeks =
        Repo.all(
          from s in "notify_sent", where: s.kind == "digest", select: s.period, order_by: s.period
        )

      assert weeks == ["2026-11-16", "2026-11-23", "2026-11-30"]
    end
  end

  test "a restarted scheduler does not send the same messages again" do
    {:ok, _} =
      Notify.save_setting(%{
        "team" => "platform",
        "budget_usd" => "10",
        "slack_webhook" => @webhook
      })

    session("a", "platform", 11.0, DateTime.add(DateTime.utc_now(), -1))

    # The test sends the tick itself, then waits until the scheduler handled it.
    tick = fn pid ->
      send(pid, :tick)
      :sys.get_state(pid)
    end

    tick.(start_supervised!({Scheduler, enabled: true, first_run: 60_000}))
    # The digest, then the 80% and the 100% alert, each with Block Kit blocks.
    for _ <- 1..3 do
      assert_received {:slack, "/services/T000/B000/secret", %{"text" => _, "blocks" => [_ | _]}}
    end

    stop_supervised!(Scheduler)
    tick.(start_supervised!({Scheduler, enabled: true, first_run: 60_000}))
    refute_received {:slack, _, _}
  end

  test "the digest says what the home page says for the same data", %{conn: conn} do
    now = DateTime.utc_now()
    # The data covers the previous 7 days, so the answers have a change.
    session("old", "platform", 1.0, DateTime.add(now, -20 * 86_400))
    session("before", "platform", 20.0, DateTime.add(now, -10 * 86_400), 3600.0)
    merged_pr("before", 1, DateTime.add(now, -10 * 86_400 + 3600))
    session("now", "platform", 30.0, DateTime.add(now, -2 * 3600), 7200.0)
    merged_pr("now", 2, DateTime.add(now, -3600))

    digest = Notify.digest("platform")
    [ratio, friction, slip] = digest.answers
    assert ratio.delta == {"↓ 50%", :bad}

    {:ok, view, _html} = live(conn, ~p"/?range=7d&team=platform")

    for {id, answer} <- [ratio: ratio, friction: friction, slip: slip] do
      assert has_element?(view, "##{id}", answer.sentence)
      assert has_element?(view, "##{id}", answer.value)
    end

    assert has_element?(view, "#ratio", elem(ratio.delta, 0))

    text = Notify.Digest.text(digest)
    assert text =~ ratio.sentence
    assert text =~ GearedWeb.Endpoint.url() <> "/?range=7d&team=platform"
  end

  test "the Slack payload has the digest blocks, with links and escaped text" do
    digest = %{
      team: "a&b",
      title: "Geared weekly digest: a&b",
      answers: [%{label: "Ratio", value: "–", sentence: "x < y", delta: nil, caveat: nil}],
      findings: [%{title: "Allow <tool>", detail: "d", url: "http://localhost:4002/permissions"}],
      url: "http://localhost:4002/?range=7d"
    }

    payload = Notify.Digest.slack(digest)
    texts = for %{text: %{text: t}} <- payload.blocks, do: t

    assert "*Ratio*: –\nx &lt; y" in texts
    assert "*<http://localhost:4002/permissions|Allow &lt;tool&gt;>*\nd" in texts
    assert payload.text =~ "x < y"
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
