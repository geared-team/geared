defmodule Geared.NotifyTimezoneTest do
  use Geared.DataCase, async: false
  alias Geared.Notify

  test "the month and the digest week are in the dashboard time zone" do
    before = Application.fetch_env(:geared, :timezone)
    Application.put_env(:geared, :timezone, "America/Sao_Paulo")

    on_exit(fn ->
      case before do
        {:ok, zone} -> Application.put_env(:geared, :timezone, zone)
        :error -> Application.delete_env(:geared, :timezone)
      end
    end)

    {:ok, _} =
      Notify.save_setting(%{
        "team" => "platform",
        "budget_usd" => "10",
        "slack_webhook" => "https://hooks.slack.com/services/T000/B000/secret"
      })

    # 22:00 on Monday 30 November in São Paulo, 01:00 on 1 December in UTC.
    Geared.Fixtures.sessions("platform", [{"a", "a@acme.com", 9.0}], ~U[2026-12-01 01:00:00Z])
    due = Notify.due(~U[2026-12-01 02:00:00Z])
    assert [alert] = Enum.filter(due, &(&1.kind == "budget"))
    assert alert.period == "2026-11"
    assert alert.payload.text =~ "budget for 2026-11"
    assert [%{kind: "digest", period: "2026-11-30"}] = due -- [alert]

    # Monday 23 November, 08:00 and 09:30 in São Paulo.
    week = fn now -> for %{kind: "digest", period: p} <- Notify.due(now), do: p end
    assert week.(~U[2026-11-23 11:00:00Z]) == ["2026-11-16"]
    assert week.(~U[2026-11-23 12:30:00Z]) == ["2026-11-23"]
  end
end
