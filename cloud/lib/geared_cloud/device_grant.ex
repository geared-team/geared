defmodule GearedCloud.DeviceGrant do
  @moduledoc "One-time approval for a personal CLI ingest token."
  use Ecto.Schema
  import Ecto.Query
  alias Geared.{Accounts, Repo, Tenant}
  alias GearedCloud.{BrowserAuth, Membership, Organizations, Storage}

  @schema_prefix "public"
  schema "cloud_device_grants" do
    field :device_hash, :binary, redact: true
    field :user_hash, :binary, redact: true
    field :expires_at, :utc_datetime
    belongs_to :membership, Membership
  end

  @ttl 600

  def start do
    now = DateTime.utc_now(:second)
    Repo.delete_all(from g in __MODULE__, where: g.expires_at <= ^now)
    device = Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
    <<a::binary-size(4), b::binary>> = code = Base.encode32(:crypto.strong_rand_bytes(5))

    Repo.insert!(%__MODULE__{
      device_hash: hash(device),
      user_hash: hash(code),
      expires_at: DateTime.add(now, @ttl)
    })

    %{device_code: device, user_code: a <> "-" <> b, expires_in: @ttl, interval: 5}
  end

  def options(identity), do: Enum.reject(Organizations.list(identity), &(&1.slug == "original"))

  def approve(identity, slug, code) when is_binary(code) and byte_size(code) <= 16 do
    with org when not is_nil(org) <- Enum.find(options(identity), &(&1.slug == slug)),
         %Membership{id: id} <-
           Repo.get_by(Membership, org_id: org.id, email: BrowserAuth.email(identity)),
         true <- Storage.exists?(org.id),
         true <-
           Tenant.run(org.id, fn ->
             case BrowserAuth.local_scope(identity, org) do
               nil -> false
               scope -> scope.user.role == "admin" or Accounts.ingest_tokens?()
             end
           end) do
      digest = code |> String.trim() |> String.upcase(:ascii) |> String.replace("-", "") |> hash()
      query = from g in valid(), where: g.user_hash == ^digest and is_nil(g.membership_id)

      case Repo.update_all(query, set: [membership_id: id]) do
        {1, _} -> {:ok, org.name}
        _ -> :error
      end
    else
      _ -> :error
    end
  end

  def approve(_, _, _), do: :error

  def redeem(code) when is_binary(code) and byte_size(code) == 43 do
    query = from g in valid(), where: g.device_hash == ^hash(code)
    approved = from g in query, where: not is_nil(g.membership_id), select: g.membership_id

    case Repo.delete_all(approved) do
      {1, [id]} -> issue(id)
      _ -> if Repo.exists?(query), do: :pending, else: :gone
    end
  end

  def redeem(_), do: :gone

  defp issue(id) do
    with %Membership{org_id: org_id, email: email} <- Repo.get(Membership, id),
         true <- Storage.exists?(org_id) do
      Tenant.run(org_id, fn ->
        Repo.transact(fn ->
          user =
            Repo.one(
              from u in Accounts.User,
                where: u.email == ^email and not is_nil(u.confirmed_at),
                lock: "FOR SHARE"
            )

          with %Accounts.User{} <- user,
               {:ok, token, _} <-
                 Accounts.create_own_ingest_token(Accounts.scope_for(user), %{name: "Geared CLI"}) do
            {:ok, token}
          else
            _ -> {:error, :gone}
          end
        end)
      end)
    else
      _ -> :gone
    end
  end

  defp valid, do: from(g in __MODULE__, where: g.expires_at > ^DateTime.utc_now(:second))
  defp hash(value), do: :crypto.hash(:sha256, value)
end
