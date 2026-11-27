defmodule Geared.Holidays do
  @moduledoc """
  The public holidays of the install, for the forecast of the usage page
  (`Geared.Analytics.Burn`). The holiday region is one setting for the
  whole install: a country and an optional state, as `Dayoff` names them.
  Without a region, Geared knows no holidays. The data is offline, in
  `Dayoff`.
  """

  import Ecto.Query

  alias Geared.Repo
  alias Geared.Holidays.Setting

  @doc "The region setting, or a new one without a region."
  def setting, do: Repo.one(from(s in Setting, limit: 1)) || %Setting{}

  def change_setting(%Setting{} = setting, attrs \\ %{}), do: Setting.changeset(setting, attrs)

  def save_setting(attrs), do: setting() |> Setting.changeset(attrs) |> Repo.insert_or_update()

  @doc "The countries of `Dayoff`, as `{name, code}` sorted by name."
  def countries, do: Dayoff.countries(language: "en") |> Enum.sort_by(&elem(&1, 1)) |> flip()

  @doc "The states of a country, as `{name, code}` sorted by name. None for a blank country."
  def states(country) when country in [nil, ""], do: []

  def states(country),
    do: Dayoff.states(country, language: "en") |> Enum.sort_by(&elem(&1, 1)) |> flip()

  defp flip(pairs), do: Enum.map(pairs, fn {code, name} -> {name, code} end)

  @doc "The name of the region of a setting, or nil without a region."
  def label(%Setting{country: nil}), do: nil

  def label(%Setting{country: country, state: state}) do
    name = Dayoff.countries(language: "en")[country] || country
    if state, do: "#{Dayoff.states(country, language: "en")[state] || state}, #{name}", else: name
  end

  @doc "The public holidays from `first` to `last` in the region of the setting."
  def dates(first, last), do: dates(setting(), first, last)

  @doc "The public holidays from `first` to `last` in the region of `setting`, as a set of dates."
  def dates(%Setting{country: nil}, _first, _last), do: MapSet.new()

  def dates(%Setting{country: country, state: state}, first, last) do
    opts = [types: [:public]] ++ if(state, do: [state: state], else: [])

    for year <- first.year..last.year,
        holiday <- Dayoff.holidays(country, year, opts),
        Date.compare(holiday.date, first) != :lt and Date.compare(holiday.date, last) != :gt,
        into: MapSet.new(),
        do: holiday.date
  end
end
