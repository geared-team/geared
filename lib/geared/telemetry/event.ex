defmodule Geared.Telemetry.Event do
  use Ecto.Schema

  schema "events" do
    field :payload_id, :id
    field :source, :string, default: "otel"
    field :source_key, :string
    field :agent, :string
    field :name, :string
    field :kind, :string
    field :session_id, :string
    field :time, :utc_datetime_usec
    field :data, :map, default: %{}
    field :attributes, :map
  end
end
