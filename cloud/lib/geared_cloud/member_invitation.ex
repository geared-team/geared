defmodule GearedCloud.MemberInvitation do
  use Ecto.Schema
  import Ecto.Changeset
  alias Geared.Accounts.User

  schema "member_invitations" do
    belongs_to :org, GearedCloud.Organization
    field :email, :string
    field :role, :string
    field :sent_by, :string
    field :token_hash, :binary, redact: true

    field :delivery, Ecto.Enum,
      values: [:unknown, :sending, :submitted, :failed],
      default: :sending

    field :expires_at, :utc_datetime
    field :accepted_at, :utc_datetime
    field :revoked_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def changeset(attrs) do
    %__MODULE__{}
    |> cast(attrs, [:email, :role])
    |> update_change(:email, &(&1 |> String.trim() |> String.downcase()))
    |> validate_required([:email, :role])
    |> validate_length(:email, max: 160, count: :bytes)
    |> validate_format(:email, ~r/\A[^@,;\s]+@[^@,;\s]+\z/)
    |> validate_inclusion(:role, User.roles())
    |> unique_constraint([:org_id, :email])
  end
end
