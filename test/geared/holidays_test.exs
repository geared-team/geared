defmodule Geared.HolidaysTest do
  use Geared.DataCase, async: true

  alias Geared.Holidays

  test "the region is a known country with an optional state of that country" do
    assert Holidays.dates(~D[2026-07-01], ~D[2026-07-31]) == MapSet.new()

    {:ok, setting} = Holidays.save_setting(%{"country" => "BR", "state" => "SP"})
    assert Holidays.label(setting) == "São Paulo, Brazil"
    # July 9 is a holiday in São Paulo only.
    assert Holidays.dates(~D[2026-07-01], ~D[2026-07-31]) == MapSet.new([~D[2026-07-09]])

    assert {:error, changeset} = Holidays.save_setting(%{"country" => "BR", "state" => "BY"})
    assert "is not a state of this country" in errors_on(changeset).state
    assert {:error, changeset} = Holidays.save_setting(%{"country" => "XX"})
    assert "is not a known country" in errors_on(changeset).country

    # A blank country removes the region and its state.
    {:ok, setting} = Holidays.save_setting(%{"country" => "", "state" => "SP"})
    assert {setting.country, setting.state} == {nil, nil}
    assert Holidays.dates(~D[2026-07-01], ~D[2026-07-31]) == MapSet.new()
  end
end
