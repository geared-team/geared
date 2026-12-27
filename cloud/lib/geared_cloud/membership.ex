defmodule GearedCloud.Membership do
  use Ecto.Schema

  schema "memberships" do
    belongs_to :org, GearedCloud.Organization
    field :role, :string
    field :email, :string
    timestamps(type: :utc_datetime)
  end
end
