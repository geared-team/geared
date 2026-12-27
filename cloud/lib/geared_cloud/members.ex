defmodule GearedCloud.Members do
  @moduledoc "Manages Cloud memberships and their local accounts in one transaction."
  import Ecto.Query
  alias Geared.Accounts.{IngestToken, User}
  alias Geared.Repo
  alias GearedCloud.{AuditEvent, MemberInvitation, Membership, Organizations, Storage}

  def with_owner(identity, slug, fun) do
    Repo.transact(fn ->
      with %{id: id} = org <- Organizations.owner(identity, slug),
           true <- Storage.exists?(id),
           %User{role: "admin", confirmed_at: confirmed} when not is_nil(confirmed) <-
             lock_user(id, org.email) do
        fun.(org)
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  def list(identity, slug) do
    with_owner(identity, slug, fn org ->
      members =
        Repo.all(
          from m in Membership, prefix: "public", where: m.org_id == ^org.id, order_by: m.email
        )

      invitations = Repo.all(from i in pending_invitations(org.id), order_by: i.email)

      history =
        Repo.all(
          from e in AuditEvent, where: e.org_id == ^org.id, order_by: [desc: e.id], limit: 50
        )

      {:ok, %{members: members, invitations: invitations, history: history}}
    end)
  end

  def pending_invitations(org_id) do
    from i in MemberInvitation,
      prefix: "public",
      where: i.org_id == ^org_id and is_nil(i.accepted_at) and is_nil(i.revoked_at)
  end

  def change_role(identity, slug, id, role) do
    with_member(identity, slug, id, fn org, member, user ->
      if role in User.roles() do
        if member.role != role, do: AuditEvent.record!(org, :role_changed, member, role)
        set_role(member, user, role)
      else
        {:error, :invalid_role}
      end
    end)
  end

  def remove(identity, slug, id) do
    with_member(identity, slug, id, fn org, member, user ->
      # Deleting the user clears the token owner. Revoke first while the user is locked.
      tokens = from t in IngestToken, where: t.user_id == ^user.id and is_nil(t.revoked_at)

      Repo.update_all(tokens, [set: [revoked_at: DateTime.utc_now(:second)]],
        prefix: Storage.prefix(org.id)
      )

      AuditEvent.record!(org, :removed, member, nil)
      Repo.delete!(user)
      Repo.delete(member)
    end)
  end

  def transfer_ownership(identity, slug, id) do
    with_member(identity, slug, id, fn org, member, user ->
      owner = Repo.get_by!(Membership, [org_id: org.id, email: org.email], prefix: "public")
      Repo.update!(Ecto.Changeset.change(owner, role: "admin"))

      Repo.update_all(pending_invitations(org.id), set: [revoked_at: DateTime.utc_now(:second)])
      AuditEvent.record!(org, :ownership_transferred, member, "owner")
      set_role(member, user, "owner")
    end)
  end

  defp set_role(member, user, role) do
    local_role = if role == "owner", do: "admin", else: role
    Repo.update!(User.role_changeset(user, local_role))
    Repo.update(Ecto.Changeset.change(member, role: role))
  end

  defp with_member(identity, slug, id, fun) do
    with_owner(identity, slug, fn org ->
      target =
        from m in Membership,
          prefix: "public",
          where: m.org_id == ^org.id and m.id == ^id and m.role != "owner",
          lock: "FOR UPDATE"

      with %Membership{role: role} = member <- Repo.one(target),
           %User{role: ^role, confirmed_at: confirmed} = user when not is_nil(confirmed) <-
             lock_user(org.id, member.email) do
        fun.(org, member, user)
      else
        _ -> {:error, :forbidden}
      end
    end)
  end

  defp lock_user(org_id, email) do
    Repo.one(from(u in User, where: u.email == ^email, lock: "FOR UPDATE"),
      prefix: Storage.prefix(org_id)
    )
  end
end
