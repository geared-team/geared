defmodule Geared.Retention.Setting do
  @moduledoc """
  How many days Geared keeps raw rows. Nil keeps every row. The table has
  at most one row.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "retention_settings" do
    field :raw_days, :integer
    timestamps(type: :utc_datetime)
  end

  def changeset(setting, attrs) do
    setting
    |> cast(attrs, [:raw_days], empty_values: [""])
    |> validate_number(:raw_days, greater_than_or_equal_to: 14)
  end
end
