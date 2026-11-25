defmodule Geared.Telemetry.Event do
  use Ecto.Schema

  schema "events" do
    field :payload_id, :id
    field :name, :string
    field :session_id, :string
    field :time, :utc_datetime_usec
    field :attributes, :map
  end
end
