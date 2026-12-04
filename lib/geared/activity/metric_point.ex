defmodule Geared.Activity.MetricPoint do
  use Ecto.Schema

  schema "metric_points" do
    field :payload_id, :id
    field :source, :string, default: "otel"
    field :source_key, :string
    field :record_hash, :integer
    field :agent, :string
    field :name, :string
    field :measure, :string
    field :instrument, :string, default: "sum"
    field :session_id, :string
    field :value, :float
    field :count, :float
    field :temporality, :integer
    field :start_time, :utc_datetime_usec
    field :time, :utc_datetime_usec
    field :attributes, :map
  end
end
