defmodule Geared.Telemetry.MetricPoint do
  use Ecto.Schema

  schema "metric_points" do
    field :payload_id, :id
    field :name, :string
    field :session_id, :string
    field :value, :float
    field :temporality, :integer
    field :start_time, :utc_datetime_usec
    field :time, :utc_datetime_usec
    field :attributes, :map
  end
end
