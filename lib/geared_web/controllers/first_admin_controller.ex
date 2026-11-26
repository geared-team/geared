defmodule GearedWeb.FirstAdminController do
  @moduledoc """
  Adds the first admin of an instance without people, without an email.

  The page needs the setup code that Geared writes to its log at each start
  while no person exists, so only a person who can read the log can use
  it. After the first person exists, the page is gone (404).

  The rule does not trust the address of the request. In a container, a
  request from the host comes from the container network, not from
  127.0.0.1. Behind a proxy on the same machine, every request from the
  internet comes from 127.0.0.1. So the address tells nothing about who
  sends the request, and `X-Forwarded-For` can be forged.
  """

  use GearedWeb, :controller

  import Phoenix.Component, only: [to_form: 2]
  require Logger
  alias Geared.Accounts
  alias GearedWeb.UserAuth

  plug :require_code

  def new(conn, _params), do: render_form(conn, to_form(%{"email" => ""}, as: :admin))

  def create(conn, %{"admin" => %{"email" => email}}) do
    case Accounts.create_first_admin(email) do
      {:ok, user} ->
        conn
        |> put_flash(:info, "You are the admin. Invite other people on the admin page.")
        |> UserAuth.log_in_user(user, %{"remember_me" => "true"})

      {:error, :exists} ->
        not_found(conn)

      {:error, changeset} ->
        render_form(conn, to_form(changeset, as: :admin, action: :insert))
    end
  end

  @doc """
  The setup code: 128 bits from the secret key. It stays the same after a
  restart and on every machine of the instance.
  """
  def code do
    GearedWeb.Endpoint.config(:secret_key_base)
    |> Plug.Crypto.KeyGenerator.generate("geared first admin", length: 16)
    |> Base.url_encode64(padding: false)
  end

  @doc "Writes the link of the page to the log while no person exists."
  def log_link do
    if not Accounts.users?() do
      Logger.info(
        "No admin exists yet. To add login, open #{url(~p"/first-admin/#{code()}")} and create the first admin."
      )
    end
  rescue
    # Before the migrations, the users table does not exist. A log line
    # must not stop the start.
    e in Postgrex.Error -> Logger.warning("No first admin link: #{Exception.message(e)}")
  end

  defp render_form(conn, form), do: render(conn, :new, form: form, code: code())

  defp require_code(conn, _opts) do
    if not Accounts.users?() and Plug.Crypto.secure_compare(conn.path_params["code"], code()),
      do: conn,
      else: not_found(conn)
  end

  defp not_found(conn) do
    conn
    |> put_status(:not_found)
    |> put_view(html: GearedWeb.ErrorHTML)
    |> render(:"404")
    |> halt()
  end
end
