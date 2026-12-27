defmodule GearedCloud.InvitationDelivery do
  @moduledoc "Tracks submission to WorkOS or the local mail service and checks link eligibility."
  import Ecto.Query
  alias Geared.Repo
  alias GearedCloud.{Invitation, MemberInvitation, MemberInvitations, WorkOS}

  def deliver(%schema{} = invitation, email, message) do
    result =
      if WorkOS.configured?(),
        do: send_invite(email),
        else: send_local(message, invitation.token_hash)

    query =
      from i in pending(schema, invitation.token_hash),
        where: i.id == ^invitation.id and i.delivery == :sending

    case result do
      {:ok, hash} ->
        case Repo.update_all(query, set: [delivery: :submitted, token_hash: hash]) do
          {1, _} -> {:ok, %{invitation | delivery: :submitted, token_hash: hash}}
          _ -> {:error, :unavailable}
        end

      _ ->
        Repo.update_all(query, set: [delivery: :failed])
        {:error, :delivery_failed}
    end
  end

  defp send_local(message, hash) do
    with adapter when not is_nil(adapter) <-
           Application.fetch_env!(:geared, Geared.Mailer)[:adapter],
         {:ok, _} <- Geared.Mailer.deliver(message) do
      {:ok, hash}
    end
  end

  defp send_invite(email) do
    with key when is_binary(key) and key != "" <- Application.get_env(:geared, :workos_api_key),
         {:ok, %{status: status, body: %{"token" => token, "email" => ^email}}}
         when status in 200..299 and is_binary(token) and byte_size(token) in 1..1024 <-
           Req.post("https://api.workos.com/user_management/invitations",
             auth: {:bearer, key},
             json: %{email: email, expires_in_days: 2},
             retry: false,
             redirect: false,
             receive_timeout: 10_000
           ) do
      {:ok, :crypto.hash(:sha256, token)}
    else
      _ -> {:error, :delivery_failed}
    end
  end

  def lookup(token) do
    hash = :crypto.hash(:sha256, token)

    owners =
      from i in redeemable(Invitation, hash), join: r in assoc(i, :request), select: r.email

    members = from i in redeemable(MemberInvitation, hash), select: i.email

    case {Repo.one(owners), Repo.one(members)} do
      {email, nil} when is_binary(email) -> {:ok, email, {Invitation, hash}}
      {nil, email} when is_binary(email) -> {:ok, email, {MemberInvitations, hash}}
      _ -> :error
    end
  end

  def redeemable(schema, hash) do
    from i in pending(schema, hash), where: i.delivery in [:submitted, :unknown]
  end

  defp pending(schema, hash) do
    from i in schema,
      where: i.token_hash == ^hash and is_nil(i.accepted_at) and is_nil(i.revoked_at),
      where: i.expires_at > ^DateTime.utc_now(:second)
  end
end
