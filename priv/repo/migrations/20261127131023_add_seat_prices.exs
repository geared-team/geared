defmodule Geared.Repo.Migrations.AddSeatPrices do
  use Ecto.Migration

  def change do
    # The monthly price of one seat in USD. Null means no price.
    alter table(:seats) do
      add :price_usd, :float
    end
  end
end
