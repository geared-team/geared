defmodule Geared.Accounts do
  @moduledoc """
  People, teams and login.

  People log in with a magic link. There is no open registration: an admin
  invites each person by email. Before the first person exists, Geared runs
  open (see `Geared.Accounts.Scope.open/0`).
  """

  import Ecto.Query, warn: false
  alias Geared.Repo

  alias Geared.Accounts.{Scope, Team, User, UserNotifier, UserToken}

  ## Scopes

  @doc """
  The scope for a request. A logged-in user gets their own scope. Without a
  user, the scope is open while nobody exists, and nil after that.
  """
  def scope_for(%User{} = user), do: user |> Repo.preload(:teams) |> Scope.for_user()
  def scope_for(nil), do: if(Repo.exists?(User), do: nil, else: Scope.open())

  ## People

  def get_user_by_email(email) when is_binary(email), do: Repo.get_by(User, email: email)

  def get_user!(id), do: Repo.get!(User, id) |> Repo.preload(:teams)

  def list_users, do: Repo.all(from u in User, order_by: u.email, preload: :teams)

  def change_invite(attrs \\ %{}), do: User.invite_changeset(%User{}, attrs)

  @doc """
  Adds a person and sends them a magic link. `url_fun` makes the link URL
  from the token.
  """
  def invite_user(attrs, url_fun) when is_function(url_fun, 1) do
    with {:ok, user} <- %User{} |> User.invite_changeset(attrs) |> Repo.insert() do
      deliver_login_instructions(user, url_fun)
      {:ok, Repo.preload(user, :teams)}
    end
  end

  @doc "Makes the person with `email` an admin, and adds them first when needed."
  def ensure_admin(email) when is_binary(email) do
    Repo.insert!(%User{email: String.trim(email), role: "admin"},
      on_conflict: [set: [role: "admin"]],
      conflict_target: :email
    )
  end

  def update_user_role(%User{} = user, role),
    do: user |> User.role_changeset(role) |> Repo.update()

  def delete_user(%User{} = user), do: Repo.delete(user)

  ## Teams

  def list_teams, do: Repo.all(from t in Team, order_by: t.name)

  def get_team!(id), do: Repo.get!(Team, id)

  def change_team(attrs \\ %{}), do: Team.changeset(%Team{}, attrs)

  def create_team(attrs), do: %Team{} |> Team.changeset(attrs) |> Repo.insert()

  def add_member(%User{} = user, %Team{} = team) do
    Repo.insert_all("team_members", [%{user_id: user.id, team_id: team.id}],
      on_conflict: :nothing
    )

    :ok
  end

  def remove_member(%User{} = user, %Team{} = team) do
    Repo.delete_all(
      from m in "team_members", where: m.user_id == ^user.id and m.team_id == ^team.id
    )

    :ok
  end

  ## Session

  @doc "Generates a session token."
  def generate_user_session_token(user) do
    {token, user_token} = UserToken.build_session_token(user)
    Repo.insert!(user_token)
    token
  end

  @doc """
  Gets the user with the given signed token.

  If the token is valid `{user, token_inserted_at}` is returned, otherwise `nil` is returned.
  """
  def get_user_by_session_token(token) do
    {:ok, query} = UserToken.verify_session_token_query(token)
    Repo.one(query)
  end

  @doc "Gets the user with the given magic link token."
  def get_user_by_magic_link_token(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token),
         {user, _token} <- Repo.one(query) do
      user
    else
      _ -> nil
    end
  end

  @doc """
  Logs the user in by magic link.

  The first login confirms the user and expires all their tokens. A later
  login expires only the magic link.
  """
  def login_user_by_magic_link(token) do
    with {:ok, query} <- UserToken.verify_magic_link_token_query(token) do
      case Repo.one(query) do
        {%User{confirmed_at: nil} = user, _token} ->
          user
          |> User.confirm_changeset()
          |> update_user_and_delete_all_tokens()

        {user, token} ->
          Repo.delete!(token)
          {:ok, {user, []}}

        nil ->
          {:error, :not_found}
      end
    else
      :error -> {:error, :not_found}
    end
  end

  @doc "Delivers the magic link login instructions to the given user."
  def deliver_login_instructions(%User{} = user, magic_link_url_fun)
      when is_function(magic_link_url_fun, 1) do
    {encoded_token, user_token} = UserToken.build_email_token(user, "login")
    Repo.insert!(user_token)
    UserNotifier.deliver_login_instructions(user, magic_link_url_fun.(encoded_token))
  end

  @doc "Deletes the signed token with the given context."
  def delete_user_session_token(token) do
    Repo.delete_all(from(UserToken, where: [token: ^token, context: "session"]))
    :ok
  end

  defp update_user_and_delete_all_tokens(changeset) do
    Repo.transact(fn ->
      with {:ok, user} <- Repo.update(changeset) do
        tokens_to_expire = Repo.all_by(UserToken, user_id: user.id)

        Repo.delete_all(from(t in UserToken, where: t.id in ^Enum.map(tokens_to_expire, & &1.id)))

        {:ok, {user, tokens_to_expire}}
      end
    end)
  end
end
