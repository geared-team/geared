defmodule GearedCloud.Operator do
  use Ecto.Schema
  import Ecto.Query
  import Ecto.Changeset
  alias Geared.{Accounts, Repo}
  alias Geared.Accounts.{Scope, User}

  schema "cloud_operators" do
    field :email, :string
    field :user_id, :id
    field :permission, :string
    field :granted_by, :string
    field :activated_at, :utc_datetime
    field :revoked_by, :string
    field :revoked_at, :utc_datetime
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def bootstrap do
    email = System.fetch_env!("GEARED_FIRST_OPERATOR")
    bootstrap(email, System.get_env("GEARED_FIRST_REVIEWER"))
  end

  def bootstrap(email, reviewer \\ nil) do
    Repo.transact(fn ->
      lock_grants()
      if Repo.exists?(__MODULE__), do: Repo.rollback(:already_initialized)

      with {:ok, manager} <- insert(email, "manager", "Bootstrap") do
        if reviewer do
          case insert(reviewer, "reviewer", "Bootstrap") do
            {:ok, _} -> :ok
            {:error, reason} -> Repo.rollback(reason)
          end
        end

        {:ok, manager}
      end
    end)
  end

  def activate(%User{confirmed_at: nil}), do: :ok

  def activate(%User{} = user) do
    Repo.update_all(from(o in active(), where: o.email == ^user.email and is_nil(o.activated_at)),
      set: [user_id: user.id, activated_at: DateTime.utc_now(:second)]
    )
  end

  defp active, do: from(o in __MODULE__, where: is_nil(o.revoked_at))

  def list,
    do: Repo.all(from o in __MODULE__, order_by: [asc_nulls_first: o.revoked_at, desc: o.id])

  def permission(%Scope{user: %User{id: id, email: email, confirmed_at: confirmed}})
      when not is_nil(confirmed) do
    Repo.one(
      from o in active(), where: o.user_id == ^id and o.email == ^email, select: o.permission
    )
  end

  def permission(_), do: nil

  def grant(scope, email, permission) do
    manage(scope, fn -> insert(email, permission, scope.user.email) end)
  end

  defp insert(email, permission, actor) do
    changeset =
      %__MODULE__{}
      |> cast(%{email: email, permission: permission}, [:email, :permission])
      |> update_change(:email, &String.trim/1)
      |> validate_required([:email, :permission])
      |> validate_format(:email, ~r/^[^@,;\s]+@[^@,;\s]+$/)
      |> validate_length(:email, max: 160, count: :graphemes)
      |> validate_inclusion(:permission, ["manager", "reviewer"])
      |> put_change(:granted_by, actor)
      |> unique_constraint(:email)
      |> unique_constraint(:user_id)

    with {:ok, operator} <- Repo.insert(changeset) do
      if user = Accounts.get_user_by_email(operator.email), do: activate(user)
      {:ok, Repo.reload!(operator)}
    end
  end

  def revoke(scope, id) do
    manage(scope, fn ->
      query = from o in active(), where: o.id == ^id and o.email != ^scope.user.email

      case Repo.update_all(query,
             set: [revoked_at: DateTime.utc_now(:second), revoked_by: scope.user.email]
           ) do
        {1, _} -> {:ok, :revoked}
        _ -> {:error, :unavailable}
      end
    end)
  end

  defp lock_grants do
    Repo.one!(
      from o in "organizations", where: o.slug == "original", select: o.id, lock: "FOR UPDATE"
    )
  end

  defp manage(scope, fun) do
    Repo.transact(fn ->
      lock_grants()
      if permission(scope) == "manager", do: fun.(), else: {:error, :forbidden}
    end)
  end
end
