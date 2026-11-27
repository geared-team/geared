defmodule Geared.Holidays.Setting do
  @moduledoc """
  The holiday region of the install: a country code and an optional state
  code of `Dayoff`. A nil country is no region. The table has at most one
  row.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "holiday_settings" do
    field :country, :string
    field :state, :string
    timestamps(type: :utc_datetime)
  end

  @doc "A blank country removes the region and the state."
  def changeset(setting, attrs) do
    setting
    |> cast(attrs, [:country, :state], empty_values: [""])
    |> clear_state_without_country()
    |> validate_inclusion(:country, Map.keys(Dayoff.countries()),
      message: "is not a known country"
    )
    |> validate_state()
  end

  defp clear_state_without_country(changeset) do
    if get_field(changeset, :country), do: changeset, else: put_change(changeset, :state, nil)
  end

  # Only a known country has states to check.
  defp validate_state(changeset) do
    country = get_field(changeset, :country)

    if country && !Keyword.has_key?(changeset.errors, :country) do
      validate_inclusion(changeset, :state, Map.keys(Dayoff.states(country)),
        message: "is not a state of this country"
      )
    else
      changeset
    end
  end
end
