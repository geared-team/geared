defmodule GearedWeb.FirstAdminController do
  @moduledoc """
  The operator can create the first admin without email delivery.
  The setup link expires after 15 minutes or when the first user exists.
  """

  use GearedWeb, :controller

  import Phoenix.Component, only: [to_form: 2]
  require Logger
  alias Geared.Accounts
  alias GearedWeb.{Endpoint, UserAuth}

  @salt "geared first admin"
  @max_age 15 * 60

  import GearedWeb.LoginLimit, only: [limit_login: 2]

  plug :limit_login, :setup when action in [:new, :create]
  plug :require_empty_instance
  plug :require_code when action in [:new, :create]

  def show(conn, _params), do: render(conn, :show)

  def new(conn, _params), do: render_form(conn, to_form(%{"email" => ""}, as: :admin))

  def create(conn, %{"admin" => %{"email" => email}}) do
    case Accounts.create_first_admin(email) do
      {:ok, user} ->
        conn =
          if Accounts.secure_setup?() do
            put_session(conn, :user_return_to, ~p"/settings/instance?setup=1")
          else
            put_flash(conn, :info, "You are the admin. Invite other people on the admin page.")
          end

        UserAuth.log_in_user(conn, user, %{"remember_me" => "true"})

      {:error, :exists} ->
        not_found(conn)

      {:error, changeset} ->
        render_form(conn, to_form(changeset, as: :admin, action: :insert))
    end
  end

  def code, do: Phoenix.Token.sign(Endpoint, @salt, :first_admin)

  @doc "Prints a short-lived link to the operator who runs the release command."
  def log_link do
    unless Accounts.users?() do
      IO.puts(Phoenix.VerifiedRoutes.unverified_url(Endpoint, setup_path(code())))
    end
  rescue
    e in Postgrex.Error -> Logger.warning("No first admin link: #{Exception.message(e)}")
  end

  # Phoenix logs request paths and filters parameters named "secret".
  defp setup_path(code), do: ~p"/first-admin/setup?secret=#{code}"

  defp render_form(conn, form),
    do: render(conn, :new, form: form, action: setup_path(conn.assigns.code))

  defp require_empty_instance(conn, _opts) do
    if Accounts.users?() do
      not_found(conn)
    else
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
    end
  end

  defp require_code(conn, _opts) do
    code =
      case conn.path_params["code"] do
        "setup" -> conn.params["secret"]
        code -> code
      end

    with true <- is_binary(code),
         {:ok, :first_admin} <- Phoenix.Token.verify(Endpoint, @salt, code, max_age: @max_age) do
      assign(conn, :code, code)
    else
      _ -> not_found(conn)
    end
  end

  defp not_found(conn) do
    conn
    |> put_status(:not_found)
    |> put_view(html: GearedWeb.ErrorHTML)
    |> render(:"404")
    |> halt()
  end
end
