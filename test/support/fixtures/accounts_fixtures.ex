defmodule Geared.AccountsFixtures do
  @moduledoc "Test helpers for people and teams."

  import Ecto.Query

  alias Geared.Accounts

  def unique_user_email, do: "user#{System.unique_integer()}@example.com"

  @doc "An invited person who has not logged in yet."
  def unconfirmed_user_fixture(attrs \\ %{}) do
    attrs = Enum.into(attrs, %{email: unique_user_email(), role: "member"})
    {:ok, user} = Accounts.invite_user(attrs, &"[TOKEN]#{&1}[TOKEN]")
    user
  end

  @doc "A person who logged in once. `teams` is a list of team names."
  def user_fixture(attrs \\ %{}) do
    {teams, attrs} = attrs |> Map.new() |> Map.pop(:teams, [])
    user = unconfirmed_user_fixture(attrs)

    token = extract_user_token(fn url -> Accounts.deliver_login_instructions(user, url) end)
    {:ok, {user, _expired_tokens}} = Accounts.login_user_by_magic_link(token)

    for name <- teams, do: Accounts.add_member(user, team_fixture(name))
    Accounts.get_user!(user.id)
  end

  @doc "The team with `name`, added when it does not exist."
  def team_fixture(name) do
    case Accounts.create_team(%{name: name}) do
      {:ok, team} -> team
      {:error, _} -> Enum.find(Accounts.list_teams(), &(&1.name == name))
    end
  end

  def extract_user_token(fun) do
    {:ok, captured_email} = fun.(&"https://geared.test/users/log-in/#{&1}")
    [_, token] = Regex.run(~r{/users/log-in/confirm\?secret=(\S+)}, captured_email.text_body)
    token
  end

  def override_token_authenticated_at(token, authenticated_at) when is_binary(token) do
    Geared.Repo.update_all(
      from(t in Accounts.UserToken, where: t.token == ^token),
      set: [authenticated_at: authenticated_at]
    )
  end

  def generate_user_magic_link_token(user) do
    {encoded_token, user_token} = Accounts.UserToken.build_email_token(user, "login")
    Geared.Repo.insert!(user_token)
    {encoded_token, user_token.token}
  end

  def offset_user_token(token, amount_to_add, unit) do
    dt = DateTime.add(DateTime.utc_now(:second), amount_to_add, unit)

    Geared.Repo.update_all(
      from(ut in Accounts.UserToken, where: ut.token == ^token),
      set: [inserted_at: dt, authenticated_at: dt]
    )
  end
end
