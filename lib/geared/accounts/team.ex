defmodule Geared.Accounts.Team do
  @moduledoc """
  A team. Its name is the `team.name` value on the stored rows, so a team
  named `platform` owns the rows with `team.name=platform`, in any case
  (`Platform` too). Two teams cannot have names that differ only in case. Teams are
  optional. `admin_made` is true for a team that an admin made on the
  admin page (`Geared.Accounts.teams?/0`).
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "teams" do
    field :name, :string
    field :admin_made, :boolean, default: false
    many_to_many :users, Geared.Accounts.User, join_through: "team_members"

    timestamps(type: :utc_datetime)
  end

  def changeset(team, attrs) do
    team
    |> cast(attrs, [:name])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name])
    |> validate_format(:name, ~r/^[A-Za-z0-9_.-]{1,80}$/,
      message: "use letters, digits, dots, dashes and underscores"
    )
    |> unique_constraint(:name, name: :teams_lower_name_index)
  end
end
