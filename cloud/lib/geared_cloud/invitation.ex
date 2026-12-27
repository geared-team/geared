defmodule GearedCloud.Invitation do
  use Ecto.Schema
  import Ecto.Query
  alias Geared.Repo
  alias GearedCloud.{AccessRequest, Organizations}

  schema "cloud_invitations" do
    belongs_to :request, AccessRequest
    field :token_hash, :binary, redact: true
    field :sent_by, :string

    field :delivery, Ecto.Enum,
      values: [:unknown, :sending, :submitted, :failed],
      default: :sending

    field :expires_at, :utc_datetime
    field :accepted_at, :utc_datetime
    field :revoked_at, :utc_datetime
    field :revoked_by, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end

  def list do
    Repo.all(
      from r in AccessRequest,
        where: r.status == "approved",
        left_join: i in __MODULE__,
        on: i.request_id == r.id and is_nil(i.revoked_at),
        where: is_nil(i.accepted_at),
        order_by: [desc: r.id],
        select: %{id: r.id, organization: r.organization, email: r.email, invitation: i}
    )
  end

  def deliver(id, actor) do
    secret = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    with {:ok, {request, invitation}} <- issue(id, actor, secret) do
      url = GearedWeb.Endpoint.url() <> "/cloud/invitation?secret=" <> secret

      email =
        Swoosh.Email.new()
        |> Swoosh.Email.from(Application.fetch_env!(:geared, :mail_from))
        |> Swoosh.Email.to(request.email)
        |> Swoosh.Email.subject("Your Geared Cloud invitation")
        |> Swoosh.Email.text_body("""
        Geared approved your request for #{request.organization}.
        Use this link to accept the invitation as the first owner.

        #{url}

        The link expires in 48 hours. It works once.
        Acceptance reserves your organization. Your reports are not available yet.
        """)

      case GearedCloud.InvitationDelivery.deliver(invitation, request.email, email) do
        {:ok, _} ->
          :ok

        {:error, _} ->
          :delivery_failed
      end
    end
  end

  defp issue(id, actor, secret) do
    Repo.transact(fn ->
      request =
        Repo.one(
          from r in AccessRequest,
            where: r.id == ^id and r.status == "approved",
            lock: "FOR UPDATE"
        )

      if is_nil(request), do: Repo.rollback(:not_approved)

      previous =
        Repo.one(
          from i in __MODULE__,
            where: i.request_id == ^id and is_nil(i.revoked_at),
            lock: "FOR UPDATE"
        )

      if previous && previous.accepted_at, do: Repo.rollback(:accepted)
      if previous, do: revoke(previous.id, actor)

      invitation =
        Repo.insert!(%__MODULE__{
          request_id: id,
          sent_by: actor.email,
          token_hash: :crypto.hash(:sha256, secret),
          expires_at: DateTime.add(DateTime.utc_now(:second), 48, :hour)
        })

      {:ok, {request, invitation}}
    end)
  end

  def revoke(id, actor) do
    query =
      from i in __MODULE__, where: i.id == ^id and is_nil(i.accepted_at) and is_nil(i.revoked_at)

    case Repo.update_all(query,
           set: [revoked_by: actor.email, revoked_at: DateTime.utc_now(:second)]
         ) do
      {1, _} -> :ok
      _ -> :unavailable
    end
  end

  def accept(secret, email) when is_binary(secret) and is_binary(email) do
    accept_hash(:crypto.hash(:sha256, secret), email)
  end

  def accept(_, _), do: {:error, :invalid}

  def accept_hash(hash, email) do
    Repo.transact(fn ->
      now = DateTime.utc_now(:second)

      query =
        from i in GearedCloud.InvitationDelivery.redeemable(__MODULE__, hash),
          select: i.request_id

      with {1, [id]} <- Repo.update_all(query, set: [accepted_at: now]),
           %AccessRequest{} = request <- Repo.get(AccessRequest, id),
           true <- request.email == String.downcase(String.trim(email)) do
        Organizations.reserve(request)
      else
        _ -> {:error, :invalid}
      end
    end)
  end
end
