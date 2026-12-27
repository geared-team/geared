defmodule GearedCloud.OrganizationStatusChange do
  use Ecto.Schema

  schema "organization_status_changes" do
    field :org_id, :id
    field :actor, :string
    field :action, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end
end
