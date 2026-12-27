defmodule GearedCloud.OrganizationController do
  use GearedWeb, :controller
  alias GearedCloud.{BrowserAuth, MemberInvitations, Members, OrganizationAdmin, Organizations}
  import Phoenix.Component, only: [to_form: 2]

  plug :identify
  plug :load_organization when action != :index

  defp identify(conn, _) do
    conn = put_resp_header(conn, "cache-control", "private, no-store")

    case BrowserAuth.identity(get_session(conn)) do
      nil ->
        conn |> redirect(to: ~p"/cloud/login") |> halt()

      identity ->
        conn
        |> assign(:identity, identity)
        |> assign(:current_scope, nil)
        |> assign(:organizations, Organizations.list(identity))
    end
  end

  defp load_organization(conn, _) do
    org = Enum.find(conn.assigns.organizations, &(&1.slug == conn.path_params["slug"]))

    if org && (org.slug == "original" or GearedCloud.Storage.exists?(org.id)) do
      assign(conn, :organization, org)
    else
      not_found(conn)
    end
  end

  def index(conn, _), do: render(conn, :index)

  def show(conn, %{"slug" => slug}) do
    case Organizations.snapshot(conn.assigns.identity, slug) do
      {:ok, report} ->
        management =
          with "owner" <- report.org.role,
               {:ok, data} <- Members.list(conn.assigns.identity, slug) do
            data
          else
            _ -> nil
          end

        render(conn, :show,
          management: management,
          report: report,
          form: to_form(%{}, as: :organization),
          invite_form: to_form(%{"role" => "member"}, as: :invitation)
        )

      {:error, :not_found} ->
        not_found(conn)
    end
  end

  def close(conn, %{"organization" => attrs}) when is_map(attrs) do
    slug = conn.assigns.organization.slug

    case OrganizationAdmin.request_closure(conn.assigns.identity, slug, attrs["confirmation"]) do
      {:ok, _} ->
        conn
        |> put_flash(
          :info,
          "You requested closure. Geared suspended access and ingestion. All data remains intact."
        )
        |> redirect(to: ~p"/o")

      {:error, :confirmation} ->
        conn
        |> put_flash(:error, "Enter the exact organization slug to request closure.")
        |> redirect(to: ~p"/o/#{slug}")

      {:error, :forbidden} ->
        not_found(conn)
    end
  end

  def close(conn, _), do: not_found(conn)

  def invite(conn, %{"invitation" => attrs}) when is_map(attrs) do
    result =
      MemberInvitations.invite(conn.assigns.identity, conn.assigns.organization.slug, attrs)

    finish(conn, result, "The mail service accepted the invitation.")
  end

  def invite(conn, _), do: not_found(conn)

  def change_role(conn, %{"member" => %{"role" => role}} = params) when is_binary(role),
    do: manage(conn, params, &Members.change_role(&1, &2, &3, role), "Role updated.")

  def change_role(conn, _), do: not_found(conn)

  def remove_member(conn, params),
    do: manage(conn, params, &Members.remove/3, "Member removed.")

  def transfer_ownership(conn, params),
    do: manage(conn, params, &Members.transfer_ownership/3, "Ownership transferred.")

  def resend(conn, params),
    do:
      manage(
        conn,
        params,
        &MemberInvitations.resend/3,
        "The mail service accepted the invitation."
      )

  def revoke(conn, params),
    do: manage(conn, params, &MemberInvitations.revoke/3, "Invitation revoked.")

  defp manage(conn, %{"id" => id}, action, message) do
    case Integer.parse(id) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 ->
        finish(conn, action.(conn.assigns.identity, conn.assigns.organization.slug, id), message)

      _ ->
        not_found(conn)
    end
  end

  defp finish(conn, {:error, :forbidden}, _), do: not_found(conn)

  defp finish(conn, result, message) do
    conn =
      case result do
        {:ok, _} ->
          put_flash(conn, :info, message)

        {:error, :delivery_failed} ->
          put_flash(conn, :error, "Email delivery failed. Send a new invitation.")

        {:error, :invalid_role} ->
          put_flash(conn, :error, "Select a valid member role.")

        {:error, :member} ->
          put_flash(conn, :error, "This person already belongs to the organization.")

        _ ->
          put_flash(conn, :error, "Check the email, role and pending invitations.")
      end

    redirect(conn, to: ~p"/o/#{conn.assigns.organization.slug}")
  end

  def open(conn, _) do
    BrowserAuth.open(conn, conn.assigns.identity, conn.assigns.organization)
  end

  defp not_found(conn), do: conn |> send_resp(404, "Organization not found.") |> halt()
end
