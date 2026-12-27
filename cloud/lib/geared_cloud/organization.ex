defmodule GearedCloud.Organization do
  use Ecto.Schema

  schema "organizations" do
    field :name, :string
    field :slug, :string
    field :ingest_requests_per_minute, :integer, default: 6000
    field :suspended_at, :utc_datetime
    belongs_to :request, GearedCloud.AccessRequest
    has_many :memberships, GearedCloud.Membership, foreign_key: :org_id
    timestamps(type: :utc_datetime)
  end
end
