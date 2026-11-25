defmodule Geared.Telemetry.Payload do
  use Ecto.Schema

  schema "otlp_payloads" do
    field :signal, :string
    field :body, :map
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
