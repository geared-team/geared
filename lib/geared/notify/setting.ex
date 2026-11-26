defmodule Geared.Notify.Setting do
  @moduledoc """
  The budget and the Slack webhook of one team. `team` is nil for all
  teams. The webhook is a secret, so the field is redacted in inspect output.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "notify_settings" do
    field :team, :string
    field :budget_usd, :float
    field :slack_webhook, :string, redact: true
    timestamps(type: :utc_datetime)
  end

  @doc "A blank webhook keeps the stored one. A blank budget removes it."
  def changeset(setting, attrs) do
    attrs = if blank?(attrs["slack_webhook"]), do: Map.delete(attrs, "slack_webhook"), else: attrs

    setting
    |> cast(attrs, [:team, :budget_usd, :slack_webhook], empty_values: [""])
    |> validate_number(:budget_usd, greater_than: 0)
    |> validate_format(:slack_webhook, ~r"^https://hooks\.slack\.com/\S+$",
      message: "must be a Slack incoming webhook URL (https://hooks.slack.com/...)"
    )
    |> unique_constraint(:team)
  end

  defp blank?(value), do: value in [nil, ""]
end
