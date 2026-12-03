defmodule Geared.Ingest.Payload do
  use Ecto.Schema

  schema "otlp_payloads" do
    field :signal, :string
    field :body, :map
    # The attributes that the ingest token sets on every row
    # (`Geared.Accounts.ingest_stamp/1`).
    field :stamp, :map, default: %{}
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
