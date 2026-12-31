defmodule GearedCloud.AccessRequest do
  use Ecto.Schema
  import Ecto.Changeset

  schema "cloud_access_requests" do
    field :organization, :string
    field :email, :string
    field :requested_by, :string
    field :status, :string, default: "pending"
    field :decided_by, :string
    field :decided_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:organization, :email])
    |> update_change(:organization, &String.trim/1)
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_required([:organization, :email])
    |> validate_length(:organization, max: 120, count: :graphemes)
    |> validate_length(:email, max: 160, count: :graphemes)
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/, message: "must be an email address")
    |> unique_constraint(:email,
      name: :pending_cloud_request,
      message: "already has a pending request for this organization"
    )
  end
end
