defmodule GearedCloud.MemberInvitations do
  import Ecto.Query
  alias Geared.{Accounts.User, Repo}
  alias GearedCloud.{AuditEvent, MemberInvitation, Membership, Members, Organization, Storage}

  def list(identity, slug) do
    case Members.with_owner(identity, slug, fn org ->
           {:ok, Repo.all(from i in Members.pending_invitations(org.id), order_by: i.email)}
         end) do
      {:ok, invitations} -> invitations
      {:error, :forbidden} -> nil
    end
  end

  def invite(identity, slug, attrs) do
    deliver(identity, slug, fn _ -> {:ok, MemberInvitation.changeset(attrs)} end)
  end

  def resend(identity, slug, id) do
    deliver(identity, slug, fn org ->
      with {:ok, previous} <- cancel(org.id, id) do
        {:ok, MemberInvitation.changeset(Map.take(previous, [:email, :role]))}
      end
    end)
  end

  def revoke(identity, slug, id), do: Members.with_owner(identity, slug, &cancel(&1.id, id))

  defp cancel(org_id, id) do
    query = from i in Members.pending_invitations(org_id), where: i.id == ^id, select: i

    case Repo.update_all(query, set: [revoked_at: DateTime.utc_now(:second)]) do
      {1, [invitation]} -> {:ok, invitation}
      _ -> {:error, :unavailable}
    end
  end

  defp deliver(identity, slug, prepare) do
    secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    result =
      Members.with_owner(identity, slug, fn org ->
        with {:ok, changeset} <- prepare.(org),
             {:ok, invite} <- Ecto.Changeset.apply_action(changeset, :insert),
             false <-
               Repo.exists?(
                 from m in Membership, where: m.org_id == ^org.id and m.email == ^invite.email
               ),
             {:ok, saved} <-
               Repo.insert(
                 Ecto.Changeset.change(changeset,
                   org_id: org.id,
                   sent_by: org.email,
                   token_hash: :crypto.hash(:sha256, secret),
                   expires_at: DateTime.add(DateTime.utc_now(:second), 48, :hour)
                 )
               ) do
          {:ok, {saved, org.name}}
        else
          true -> {:error, :member}
          error -> error
        end
      end)

    with {:ok, {invite, name}} <- result do
      send_email(invite, name, secret)
    end
  end

  defp send_email(invite, name, secret) do
    url = GearedWeb.Endpoint.url() <> "/cloud/member-invitation?secret=" <> secret

    email =
      Swoosh.Email.new()
      |> Swoosh.Email.from(Application.fetch_env!(:geared, :mail_from))
      |> Swoosh.Email.to(invite.email)
      |> Swoosh.Email.subject("Join an organization on Geared Cloud")
      |> Swoosh.Email.text_body(
        "You have an invitation to join #{name} with the #{invite.role} role. Use this link once within 48 hours.\n\n#{url}\n"
      )

    GearedCloud.InvitationDelivery.deliver(invite, invite.email, email)
  end

  def accept(secret, email) when is_binary(secret) and is_binary(email) do
    accept_hash(:crypto.hash(:sha256, secret), email)
  end

  def accept(_, _), do: {:error, :invalid}

  def accept_hash(hash, email) do
    Repo.transact(fn ->
      now = DateTime.utc_now(:second)

      query =
        from i in GearedCloud.InvitationDelivery.redeemable(MemberInvitation, hash),
          where: i.email == ^String.trim(email)

      sender =
        from i in query,
          where: i.org_id == parent_as(:owner).org_id and i.sent_by == parent_as(:owner).email

      owner =
        from org in Organization,
          join: m in assoc(org, :memberships),
          as: :owner,
          select: m,
          where: is_nil(org.suspended_at),
          where: m.role == "owner" and exists(subquery(sender)),
          lock: "FOR UPDATE"

      with %Membership{} <- Repo.one(owner),
           {1, [invite]} <- Repo.update_all(from(i in query, select: i), set: [accepted_at: now]),
           true <- Storage.exists?(invite.org_id),
           true <- invite.role in User.roles(),
           %{id: id} when not is_nil(id) <-
             Repo.insert!(
               %Membership{org_id: invite.org_id, email: invite.email, role: invite.role},
               on_conflict: :nothing
             ),
           %{id: uid} when not is_nil(uid) <-
             Repo.insert!(%User{email: invite.email, role: invite.role, confirmed_at: now},
               prefix: Storage.prefix(invite.org_id),
               on_conflict: :nothing
             ) do
        AuditEvent.joined!(invite)
        {:ok, invite.org_id}
      else
        _ -> {:error, :invalid}
      end
    end)
  end
end
