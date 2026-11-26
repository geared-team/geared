defmodule Geared.Notify.EncryptedWebhookTest do
  use GearedWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Geared.{Notify, Repo}
  alias Geared.Notify.{EncryptedWebhook, Setting}

  @webhook "https://hooks.slack.com/services/T000/B000/secret"

  defp stored(team) do
    %{rows: [[value]]} =
      Repo.query!(
        "SELECT slack_webhook FROM notify_settings WHERE team IS NOT DISTINCT FROM $1",
        [team]
      )

    value
  end

  defp insert_raw(team, value) do
    Repo.query!(
      "INSERT INTO notify_settings (team, slack_webhook, inserted_at, updated_at) VALUES ($1, $2, now(), now())",
      [team, value]
    )
  end

  test "stores the webhook encrypted and reads it back" do
    {:ok, _} = Notify.save_setting(%{"team" => "platform", "slack_webhook" => @webhook})

    value = stored("platform")
    refute value =~ "hooks.slack.com"
    assert <<1, _nonce::binary-12, _tag::binary-16, _ciphertext::binary>> = Base.decode64!(value)
    assert Notify.get_setting("platform").slack_webhook == @webhook

    # Each write uses a new nonce.
    {:ok, _} = Notify.save_setting(%{"team" => "platform", "budget_usd" => "10"})
    assert stored("platform") != value
    assert Notify.get_setting("platform").slack_webhook == @webhook
  end

  test "reads a plain webhook from before encryption and encrypts it on the next save" do
    insert_raw("platform", @webhook)
    assert Notify.get_setting("platform").slack_webhook == @webhook

    {:ok, _} = Notify.save_setting(%{"team" => "platform", "budget_usd" => "10"})
    refute stored("platform") =~ "hooks.slack.com"
    assert Notify.get_setting("platform").slack_webhook == @webhook
  end

  test "the task encrypts every plain webhook" do
    insert_raw(nil, @webhook)
    {:ok, _} = Notify.save_setting(%{"team" => "platform", "slack_webhook" => @webhook})

    assert Notify.encrypt_webhooks() == 1
    refute stored(nil) =~ "hooks.slack.com"
    assert Notify.get_setting(nil).slack_webhook == @webhook
    assert Notify.encrypt_webhooks() == 0
  end

  test "a webhook encrypted with another key shows an error and is not sent", %{conn: conn} do
    other_secret = String.duplicate("x", 64)
    other = EncryptedWebhook.encrypt(@webhook, other_secret)
    assert EncryptedWebhook.decrypt(other, other_secret) == {:ok, @webhook}
    insert_raw(nil, other)

    setting = Notify.get_setting(nil)
    assert setting.slack_webhook == :unreadable
    refute Setting.sendable?(setting, DateTime.utc_now())
    assert Notify.due(DateTime.utc_now()) == []

    {:ok, view, _html} = live(conn, ~p"/settings")
    assert has_element?(view, "#webhook-error-#{setting.id}", "cannot decrypt")

    # A new webhook replaces it.
    {:ok, _} = Notify.save_setting(%{"team" => "", "slack_webhook" => @webhook})
    assert Notify.get_setting(nil).slack_webhook == @webhook
  end
end
