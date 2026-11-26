defmodule Geared.NotifyExternalTest do
  @moduledoc """
  Sends real messages to Slack. Excluded by default. To run it, make an
  incoming webhook for a test channel, then run:

      GEARED_SLACK_TEST_WEBHOOK=https://hooks.slack.com/services/... mix test --include external

  The test channel gets two digests: a test digest and a weekly digest.
  """

  use Geared.DataCase, async: true

  alias Geared.Notify

  @moduletag :external
  @webhook System.get_env("GEARED_SLACK_TEST_WEBHOOK")

  @skip "GEARED_SLACK_TEST_WEBHOOK is not set, so the Slack test is skipped. Set it to a Slack incoming webhook to send to Slack."

  if is_nil(@webhook) do
    @moduletag skip: @skip
    if :external in ExUnit.configuration()[:include], do: IO.puts(@skip)
  end

  test "Slack accepts the test digest and the weekly digest" do
    {:ok, _} = Notify.save_setting(%{"team" => "", "slack_webhook" => @webhook})
    now = DateTime.utc_now()

    assert {%{title: "Geared weekly digest: all teams"}, :sent} = Notify.send_test_digest(nil)

    assert %{sent: 1, failed: 0} = Notify.run(now)
    assert Notify.due(now) == []
    assert Notify.get_setting(nil).slack_error == nil
  end
end
