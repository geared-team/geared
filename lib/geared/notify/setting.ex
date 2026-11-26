defmodule Geared.Notify.Setting do
  @moduledoc """
  The budget and the Slack webhook of one team. `team` is nil for all
  teams. The webhook is a secret: the column is encrypted
  (`Geared.Notify.EncryptedWebhook`), and the field is redacted in inspect
  output. A webhook that Geared cannot decrypt is `:unreadable`.

  `slack_error` and `slack_retry_at` keep the result of the last send to the
  webhook: Slack refused the webhook for good, or asked Geared to wait.
  Geared sends nothing to the webhook while one of them applies. A new
  webhook clears both.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "notify_settings" do
    field :team, :string
    field :budget_usd, :float
    field :slack_webhook, Geared.Notify.EncryptedWebhook, redact: true
    field :slack_error, :string
    field :slack_retry_at, :utc_datetime
    timestamps(type: :utc_datetime)
  end

  @doc """
  A blank webhook keeps the stored one. A blank budget removes it. Every
  save writes the stored webhook again, so a plain webhook from before
  encryption gets encrypted.
  """
  def changeset(setting, attrs) do
    attrs = if blank?(attrs["slack_webhook"]), do: Map.delete(attrs, "slack_webhook"), else: attrs

    setting
    |> cast(attrs, [:team, :budget_usd, :slack_webhook], empty_values: [""])
    |> validate_number(:budget_usd, greater_than: 0)
    |> validate_format(:slack_webhook, ~r"^https://hooks\.slack\.com/\S+$",
      message: "must be a Slack incoming webhook URL (https://hooks.slack.com/...)"
    )
    |> unique_constraint(:team)
    |> clear_state_on_new_webhook()
    |> encrypt_stored_webhook()
  end

  @doc "Whether Geared may send to the webhook of the setting at `now`."
  def sendable?(%__MODULE__{} = s, now) do
    is_binary(s.slack_webhook) and is_nil(s.slack_error) and
      (is_nil(s.slack_retry_at) or DateTime.compare(s.slack_retry_at, now) != :gt)
  end

  @doc "The reason why Geared sends nothing to the webhook of the setting, or nil."
  def webhook_error(%__MODULE__{slack_webhook: :unreadable}),
    do: "Geared cannot decrypt this webhook, because SECRET_KEY_BASE changed."

  def webhook_error(%__MODULE__{slack_error: nil}), do: nil
  def webhook_error(%__MODULE__{slack_error: error}), do: "Slack refused this webhook (#{error})."

  defp encrypt_stored_webhook(changeset) do
    case changeset.data.slack_webhook do
      url when is_binary(url) and not is_map_key(changeset.changes, :slack_webhook) ->
        force_change(changeset, :slack_webhook, url)

      _ ->
        changeset
    end
  end

  defp clear_state_on_new_webhook(changeset) do
    if changed?(changeset, :slack_webhook),
      do: change(changeset, slack_error: nil, slack_retry_at: nil),
      else: changeset
  end

  defp blank?(value), do: value in [nil, ""]
end
