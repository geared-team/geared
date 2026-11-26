defmodule Geared.Repo.Migrations.NotifyWebhookState do
  use Ecto.Migration

  def change do
    # The result of the last send to the webhook of the setting. Slack
    # refused the webhook for good (slack_error), or asked Geared to wait
    # (slack_retry_at).
    alter table(:notify_settings) do
      add :slack_error, :text
      add :slack_retry_at, :utc_datetime
    end
  end
end
