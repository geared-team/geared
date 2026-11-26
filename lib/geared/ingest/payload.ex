defmodule Geared.Ingest.Payload do
  use Ecto.Schema

  schema "otlp_payloads" do
    field :signal, :string
    field :body, :map
    # The team of the ingest token that sent the payload, or nil.
    field :team, :string
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
