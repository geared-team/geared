defmodule Geared.Repo.Migrations.CreateHolidaySettings do
  use Ecto.Migration

  def change do
    # At most one row. Without a row, or with country NULL, the forecast
    # knows no public holidays.
    create table(:holiday_settings) do
      add :country, :string
      add :state, :string
      timestamps(type: :utc_datetime)
    end
  end
end
