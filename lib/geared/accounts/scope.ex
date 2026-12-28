defmodule Geared.Accounts.Scope do
  @moduledoc """
  Who makes a request, and their role. Access does not depend on teams:
  every role reads the org totals, admins and leads see every person, and
  a member sees only their own person (`Geared.Accounts.analytics_filters/3`).
  Before the first person exists, Geared runs open: `open/0` gives
  everyone the view of an admin, so a single developer needs no login.
  """

  alias Geared.Accounts.User

  defstruct user: nil, role: nil, organization_name: nil, demo?: false

  @doc "The scope of a person."
  def for_user(%User{} = user), do: %__MODULE__{user: user, role: user.role}

  def demo, do: %__MODULE__{role: "lead", organization_name: "Sample workspace", demo?: true}

  @doc "The scope of an install that has no people yet."
  def open, do: %__MODULE__{user: nil, role: "admin"}
end
