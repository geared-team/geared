defmodule Geared.Seats.Seat do
  use Ecto.Schema

  schema "seats" do
    field :agent, :string
    field :count, :integer
    field :price_usd, :float
    timestamps(type: :utc_datetime)
  end
end
