defmodule Geared.Accounts.PracticeHelper do
  @moduledoc """
  A practice that a person offers help with, for example plan mode. The
  practice is a key of `Geared.Analytics.Practices.all/0`. Only the person
  adds or removes their own rows (`Geared.Accounts.set_helper/3`).
  """

  use Ecto.Schema

  schema "practice_helpers" do
    belongs_to :user, Geared.Accounts.User
    field :practice, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
