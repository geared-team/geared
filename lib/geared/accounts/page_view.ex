defmodule Geared.Accounts.PageView do
  @moduledoc """
  One view of a person page by someone other than the person
  (`Geared.Accounts.log_page_view/2`). `person` is the lower case email of
  the page.
  """

  use Ecto.Schema

  schema "person_page_views" do
    field :person, :string
    belongs_to :viewer, Geared.Accounts.User
    field :viewed_at, :utc_datetime
  end
end
