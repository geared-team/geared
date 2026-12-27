defmodule GearedCloud.BrowserAuth do
  @moduledoc "Checks the public login and membership before selecting a dashboard database."
  alias Geared.{Accounts, Tenant}
  alias GearedCloud.{Login, Organizations, Storage}

  def open(conn, identity, org) do
    cond do
      org.slug == "original" ->
        opened(Plug.Conn.delete_session(conn, :tenant_id), identity, org)

      Tenant.run(org.id, fn -> local_scope(identity, org) end) ->
        opened(Plug.Conn.put_session(conn, :tenant_id, org.id), identity, org)

      true ->
        Plug.Conn.send_resp(conn, 404, "Organization not found.")
    end
  end

  defp opened(conn, identity, org) do
    GearedCloud.AuditEvent.opened!(org.id, email(identity))
    Phoenix.Controller.redirect(conn, to: "/")
  end

  def identity(%{"cloud_session" => secret}), do: Login.identity(secret)

  def identity(%{"user_token" => token}) do
    case Accounts.get_user_by_session_token(token) do
      {%{confirmed_at: confirmed} = user, _} when not is_nil(confirmed) ->
        Accounts.scope_for(user)

      _ ->
        nil
    end
  end

  def identity(_), do: nil

  def scope(%{"tenant_id" => id} = session) when is_integer(id) and id > 0 do
    with {identity, org} <- Tenant.run(nil, fn -> membership(session, id) end) do
      Tenant.select(id)
      local_scope(identity, org)
    end
  end

  def scope(_), do: nil

  defp membership(session, id) do
    with identity when not is_nil(identity) <- identity(session),
         org when not is_nil(org) <- Enum.find(Organizations.list(identity), &(&1.id == id)),
         true <- Storage.exists?(id) do
      {identity, org}
    else
      _ -> nil
    end
  end

  def local_scope(identity, org) do
    role = if org.role == "owner", do: "admin", else: org.role

    case Accounts.get_user_by_email(email(identity)) do
      %{confirmed_at: confirmed, role: ^role} = user when not is_nil(confirmed) ->
        %{Accounts.scope_for(user) | organization_name: org.name}

      _ ->
        nil
    end
  end

  def email(%Login{email: email}), do: email
  def email(%{user: user}), do: user.email
end
