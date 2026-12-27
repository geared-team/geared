defmodule GearedCloud.Login do
  @moduledoc "A Cloud login can only read the organizations of the verified recipient."
  import Ecto.Query
  alias Geared.Repo

  defstruct [:email]

  defp active?(email) do
    byte_size(email) in 1..160 and GearedCloud.Organizations.member?(%__MODULE__{email: email})
  end

  def verified_session(email) do
    if active?(email), do: {:ok, issue(email, true, 28_800)}, else: {:error, :invalid}
  end

  def send_link(address) do
    email = String.trim(address)

    with true <- active?(email),
         adapter when not is_nil(adapter) <-
           Application.fetch_env!(:geared, Geared.Mailer)[:adapter] do
      secret = issue(email, false, 900)
      url = GearedWeb.Endpoint.url() <> "/cloud/login?secret=" <> secret

      Swoosh.Email.new()
      |> Swoosh.Email.from(Application.fetch_env!(:geared, :mail_from))
      |> Swoosh.Email.to(email)
      |> Swoosh.Email.subject("Log in to Geared Cloud")
      |> Swoosh.Email.text_body(
        "Use this link once within 15 minutes to log in to Geared Cloud.\n\n#{url}\n"
      )
      |> Geared.Mailer.deliver()
    end
  end

  defp issue(email, session, seconds) do
    secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    now = DateTime.utc_now(:second)
    Repo.delete_all(from t in "cloud_login_tokens", where: t.expires_at <= ^now)

    Repo.insert_all("cloud_login_tokens", [
      %{
        email: email,
        session: session,
        expires_at: DateTime.add(now, seconds),
        token_hash: :crypto.hash(:sha256, secret)
      }
    ])

    secret
  end

  defp token(secret, session) do
    hash = :crypto.hash(:sha256, secret)

    from t in "cloud_login_tokens",
      where:
        t.token_hash == ^hash and t.session == ^session and
          t.expires_at > ^DateTime.utc_now(:second)
  end

  def redeem(secret) do
    Repo.transact(fn ->
      case Repo.delete_all(from t in token(secret, false), select: t.email) do
        {1, [email]} -> verified_session(email)
        _ -> {:error, :invalid}
      end
    end)
  end

  def identity(secret) when is_binary(secret) do
    if email = Repo.one(from t in token(secret, true), select: t.email),
      do: %__MODULE__{email: email}
  end

  def identity(_), do: nil

  def logout(secret) when is_binary(secret), do: Repo.delete_all(token(secret, true))
  def logout(_), do: :ok
end
