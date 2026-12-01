defmodule Geared.Analytics.Configs.Group do
  @moduledoc """
  A named set of configuration fingerprints, for example "with the
  security MCP". An admin names the groups on `/practices/configurations`, and
  `/practices` compares each with the other sessions
  (`Geared.Analytics.SessionDrivers.config_group/1`).
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "config_groups" do
    field :name, :string
    field :fingerprints, {:array, :string}, default: []
    timestamps(type: :utc_datetime)
  end

  def changeset(group, attrs) do
    group
    |> cast(attrs, [:name, :fingerprints])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_length(:name, max: 80)
    |> then(fn cs ->
      if get_field(cs, :fingerprints) == [],
        do: add_error(cs, :fingerprints, "select at least one configuration"),
        else: cs
    end)
    |> unique_constraint(:name, message: "a group has this name")
  end
end
