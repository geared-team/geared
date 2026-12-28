defmodule GearedWeb.UserAuth do
  @moduledoc """
  Browser sessions and access checks for controllers and LiveViews.
  """

  use GearedWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  alias Geared.Accounts

  # Make the remember me cookie valid for 14 days. This should match
  # the session validity setting in UserToken.
  @max_cookie_age_in_days 14
  @remember_me_cookie "_geared_web_user_remember_me"
  @remember_me_options [
    sign: true,
    max_age: @max_cookie_age_in_days * 24 * 60 * 60,
    same_site: "Lax"
  ]

  # How old the session token should be before a new one is issued. When a request is made
  # with a session token older than this value, then a new session token will be created
  # and the session and remember-me cookies (if set) will be updated with the new token.
  # Lowering this value will result in more tokens being created by active users. Increasing
  # it will result in less time before a session token expires for a user to get issued a new
  # token. This can be set to a value greater than `@max_cookie_age_in_days` to disable
  # the reissuing of tokens completely.
  @session_reissue_age_in_days 7

  if Application.compile_env(:geared, :cloud) do
    defguardp organization_session?(session)
              when is_map_key(session, "tenant_id") or is_map_key(session, "cloud_session")

    defp logout_redirect(%{"workos_sid" => sid}),
      do: [external: GearedCloud.WorkOS.logout_url(sid)]

    defp logout_redirect(%{"cloud_session" => _}), do: [to: "/cloud/login"]
    defp logout_redirect(_), do: [to: ~p"/"]

    defp logout_cloud(session), do: GearedCloud.Login.logout(session)
    defp activate_operator(user), do: GearedCloud.Operator.activate(user)
  else
    defp logout_redirect(_), do: [to: ~p"/"]
    defp logout_cloud(_), do: :ok
    defp activate_operator(_user), do: :ok
  end

  @doc """
  Logs the user in.

  Redirects to the session's `:user_return_to` path
  or falls back to the `signed_in_path/1`.
  """
  def log_in_user(conn, user, params \\ %{}) do
    activate_operator(user)
    user_return_to = get_session(conn, :user_return_to)

    conn
    |> create_or_extend_session(user, params)
    |> delete_session(:user_return_to)
    |> redirect(to: user_return_to || signed_in_path(conn))
  end

  if Application.compile_env(:geared, :cloud) do
    def login_cloud(conn, session) do
      logout_cloud(get_session(conn, :cloud_session))

      conn
      |> renew_session(nil)
      |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
      |> put_session(:cloud_session, session)
    end
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn) do
    destination = logout_redirect(get_session(conn))
    logout_cloud(get_session(conn, :cloud_session))
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_user_session_token(user_token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      GearedWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session(nil)
    |> delete_resp_cookie(@remember_me_cookie, @remember_me_options)
    |> redirect(destination)
  end

  @doc """
  Authenticates the user by looking into the session and remember me token.

  Will reissue the session token if it is older than the configured age.
  """
  def fetch_current_scope_for_user(conn, _opts) do
    conn = fetch_scope(conn, get_session(conn))

    if get_session(conn, :demo) &&
         !match?(%{role: "admin", user: %{}}, conn.assigns[:current_scope]),
       do: delete_session(conn, :demo),
       else: conn
  end

  if Application.compile_env(:geared, :cloud) do
    def require_public_session(conn, _) do
      if organization_session?(get_session(conn)),
        do: conn |> redirect(to: "/o") |> halt(),
        else: conn
    end

    defp fetch_scope(conn, session) when organization_session?(session) do
      case GearedCloud.BrowserAuth.scope(session) do
        nil -> conn |> redirect(to: "/o") |> halt()
        scope -> assign(conn, :current_scope, scope)
      end
    end
  else
    def require_public_session(conn, _), do: conn
  end

  defp fetch_scope(conn, _session) do
    with {token, conn} <- ensure_user_token(conn),
         {user, token_inserted_at} <- Accounts.get_user_by_session_token(token) do
      conn
      |> assign(:current_scope, Accounts.scope_for(user))
      |> maybe_reissue_user_session_token(user, token_inserted_at)
    else
      nil -> assign(conn, :current_scope, Accounts.scope_for(nil))
    end
  end

  defp ensure_user_token(conn) do
    if token = get_session(conn, :user_token) do
      {token, conn}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if token = conn.cookies[@remember_me_cookie] do
        {token, conn |> put_token_in_session(token) |> put_session(:user_remember_me, true)}
      else
        nil
      end
    end
  end

  # Reissue the session token if it is older than the configured reissue age.
  defp maybe_reissue_user_session_token(conn, user, token_inserted_at) do
    token_age = DateTime.diff(DateTime.utc_now(:second), token_inserted_at, :day)

    if token_age >= @session_reissue_age_in_days do
      create_or_extend_session(conn, user, %{})
    else
      conn
    end
  end

  # This function is the one responsible for creating session tokens
  # and storing them safely in the session and cookies. It may be called
  # either when logging in or to renew a session which will soon expire.
  #
  # When the session is created, rather than extended, the renew_session
  # function will clear the session to avoid fixation attacks. See the
  # renew_session function to customize this behaviour.
  defp create_or_extend_session(conn, user, params) do
    token = Accounts.generate_user_session_token(user)
    remember_me = get_session(conn, :user_remember_me)

    conn
    |> renew_session(user)
    |> put_token_in_session(token)
    |> maybe_write_remember_me_cookie(token, params, remember_me)
  end

  # Do not renew session if the user is already logged in
  # to prevent CSRF errors or data being lost in tabs that are still open
  defp renew_session(conn, user) when conn.assigns.current_scope.user.id == user.id do
    conn
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn, _user) do
  #       delete_csrf_token()
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn, _user) do
    delete_csrf_token()

    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}, _),
    do: write_remember_me_cookie(conn, token)

  defp maybe_write_remember_me_cookie(conn, token, _params, true),
    do: write_remember_me_cookie(conn, token)

  defp maybe_write_remember_me_cookie(conn, _token, _params, _), do: conn

  defp write_remember_me_cookie(conn, token) do
    conn
    |> put_session(:user_remember_me, true)
    |> put_resp_cookie(@remember_me_cookie, token, @remember_me_options)
  end

  defp put_token_in_session(conn, token) do
    conn
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, user_session_topic(token))
  end

  @doc """
  Disconnects existing sockets for the given tokens.
  """
  def disconnect_sessions(tokens) do
    Enum.each(tokens, fn %{token: token} ->
      GearedWeb.Endpoint.broadcast(user_session_topic(token), "disconnect", %{})
    end)
  end

  defp user_session_topic(token), do: "users_sessions:#{Base.url_encode64(token)}"

  @doc """
  Handles mounting and authenticating the current_scope in LiveViews.

  ## `on_mount` arguments

    * `:public_only` - Keeps organization sessions out of platform pages.

    * `:mount_current_scope` - Assigns current_scope to socket assigns, or
      nil when nobody is logged in.

    * `:require_authenticated` - Assigns current_scope and redirects to the
      login page when there is no scope.

    * `:require_admin` - Like `:require_authenticated`, and redirects to the
      home page when the person is not an admin.

    * `:require_lead` - Like `:require_authenticated`, and redirects to the
      home page when the person is not an admin or a lead. These pages show
      team views, as the people page does for admins and leads.
  """
  def on_mount(stage, params, session, socket)

  if Application.compile_env(:geared, :cloud) do
    def on_mount(:public_only, _, session, socket) when organization_session?(session),
      do: {:halt, Phoenix.LiveView.redirect(socket, to: "/o")}

    def on_mount(:require_authenticated, _, session, socket)
        when organization_session?(session) do
      case GearedCloud.BrowserAuth.scope(session) do
        nil ->
          {:halt, Phoenix.LiveView.redirect(socket, to: "/o")}

        scope ->
          check = fn socket ->
            case GearedCloud.BrowserAuth.scope(session) do
              ^scope -> {:cont, socket}
              _ -> {:halt, Phoenix.LiveView.redirect(socket, to: "/o")}
            end
          end

          check_callback = fn _, _, socket -> check.(socket) end

          socket =
            socket
            |> Phoenix.Component.assign(:current_scope, scope)
            |> Phoenix.LiveView.attach_hook(:membership, :handle_event, check_callback)
            |> Phoenix.LiveView.attach_hook(:membership, :handle_params, check_callback)
            |> Phoenix.LiveView.attach_hook(:membership, :handle_async, check_callback)
            |> Phoenix.LiveView.attach_hook(:membership, :handle_info, fn _, socket ->
              check.(socket)
            end)

          {:cont, GearedCloud.ProductAnalytics.attach(socket)}
      end
    end
  end

  def on_mount(:public_only, _, _, socket), do: {:cont, socket}

  def on_mount(:mount_current_scope, params, session, socket) do
    with {:cont, socket} <- on_mount(:public_only, params, session, socket) do
      {:cont, mount_current_scope(socket, session)}
    end
  end

  unless Application.compile_env(:geared, :cloud) do
    def on_mount(:require_authenticated, _, %{"demo" => true} = session, socket) do
      with {:cont, socket} <- mount_authenticated(socket, session) do
        cond do
          not match?(%{role: "admin"}, socket.assigns.current_scope.user) ->
            {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/users/log-in")}

          socket.view in [GearedWeb.SetupLive, GearedWeb.AccountLive] ->
            {:halt,
             socket
             |> Phoenix.LiveView.put_flash(:info, "Exit the demo to open this page.")
             |> Phoenix.LiveView.redirect(to: ~p"/")}

          true ->
            Geared.Tenant.select(:demo)
            {:cont, Phoenix.Component.assign(socket, :current_scope, Accounts.Scope.demo())}
        end
      end
    end
  end

  def on_mount(:require_authenticated, _, session, socket),
    do: mount_authenticated(socket, session)

  def on_mount(:require_admin, params, session, socket) do
    case on_mount(:require_authenticated, params, session, socket) do
      {:cont, %{assigns: %{current_scope: %{role: "admin"}}} = socket} ->
        {:cont,
         Phoenix.LiveView.attach_hook(socket, :check_admin, :handle_event, fn _, _, socket ->
           if Accounts.admin?(socket.assigns.current_scope.user),
             do: {:cont, socket},
             else: {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/")}
         end)}

      {:cont, socket} ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, "Only an admin can open this page.")
         |> Phoenix.LiveView.redirect(to: ~p"/")}

      halt ->
        halt
    end
  end

  def on_mount(:require_lead, params, session, socket) do
    case on_mount(:require_authenticated, params, session, socket) do
      {:cont, %{assigns: %{current_scope: %{role: role}}} = socket}
      when role in ["admin", "lead"] ->
        {:cont, socket}

      {:cont, socket} ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, "Only an admin or a lead can open this page.")
         |> Phoenix.LiveView.redirect(to: ~p"/")}

      halt ->
        halt
    end
  end

  if Application.compile_env(:geared, :cloud) do
    defp attach_analytics(socket), do: GearedCloud.ProductAnalytics.attach(socket)
  else
    defp attach_analytics(socket), do: socket
  end

  defp mount_authenticated(socket, session) do
    socket = mount_current_scope(socket, session)

    if socket.assigns.current_scope do
      {:cont, attach_analytics(socket)}
    else
      {path, message} = anonymous_redirect()

      socket =
        socket
        |> Phoenix.LiveView.put_flash(:error, message)
        |> Phoenix.LiveView.redirect(to: path)

      {:halt, socket}
    end
  end

  defp mount_current_scope(socket, session) do
    Phoenix.Component.assign_new(socket, :current_scope, fn ->
      {user, _} =
        if user_token = session["user_token"] do
          Accounts.get_user_by_session_token(user_token)
        end || {nil, nil}

      Accounts.scope_for(user)
    end)
  end

  @doc "Returns the path to redirect to after log in."
  def signed_in_path(_conn), do: ~p"/"

  @doc """
  Plug for routes that require the user to be authenticated.
  """
  def require_authenticated_user(conn, _opts) do
    if conn.assigns.current_scope do
      conn
    else
      {path, message} = anonymous_redirect()

      conn
      |> put_flash(:error, message)
      |> maybe_store_return_to()
      |> redirect(to: path)
      |> halt()
    end
  end

  defp anonymous_redirect do
    if Accounts.secure_setup?() and not Accounts.users?() do
      {~p"/first-admin", "Create the first admin to open the dashboard."}
    else
      {~p"/users/log-in", "You must log in to access this page."}
    end
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn
end
