defmodule Geared.Accounts.Scope do
  @moduledoc """
  Who makes a request and which teams they may see.

  `teams` is `:all` for an admin, else the names of the teams of the
  person. Before the first person exists, Geared runs open: `open/0` gives
  everyone the view of an admin, so a single developer needs no login.
  """

  alias Geared.Accounts.User

  defstruct user: nil, role: nil, teams: []

  @doc "The scope of a person. The teams of the user must be preloaded."
  def for_user(%User{role: "admin"} = user),
    do: %__MODULE__{user: user, role: "admin", teams: :all}

  def for_user(%User{} = user),
    do: %__MODULE__{user: user, role: user.role, teams: Enum.map(user.teams, & &1.name)}

  @doc "The scope of an install that has no people yet."
  def open, do: %__MODULE__{user: nil, role: "admin", teams: :all}
end
