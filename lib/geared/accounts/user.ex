defmodule Geared.Accounts.User do
  @moduledoc """
  A person who logs in with a magic link sent to their email.

  Roles:

  - `admin`: sees everything and manages people, teams and ingest tokens.
  - `lead`: sees all data, every person included.
  - `member`: sees the org totals on the aggregate pages and their own person page.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(admin lead member)

  schema "users" do
    field :email, :string
    field :role, :string, default: "member"
    field :confirmed_at, :utc_datetime
    field :authenticated_at, :utc_datetime, virtual: true

    many_to_many :teams, Geared.Accounts.Team, join_through: "team_members", on_replace: :delete

    timestamps(type: :utc_datetime)
  end

  def roles, do: @roles

  @doc "A changeset for a person that an admin invites."
  def invite_changeset(user, attrs) do
    user
    |> cast(attrs, [:email, :role])
    |> validate_required([:email, :role])
    |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/,
      message: "must have the @ sign and no spaces"
    )
    |> validate_length(:email, max: 160, count: :graphemes)
    |> validate_inclusion(:role, @roles)
    |> unsafe_validate_unique(:email, Geared.Repo)
    |> unique_constraint(:email)
  end

  @doc "A changeset that changes the role."
  def role_changeset(user, role) do
    user |> change(role: role) |> validate_inclusion(:role, @roles)
  end

  @doc "Confirms the account by setting `confirmed_at`."
  def confirm_changeset(user) do
    change(user, confirmed_at: DateTime.utc_now(:second))
  end
end
