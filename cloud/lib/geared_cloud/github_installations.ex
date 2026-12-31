defmodule GearedCloud.GitHubInstallations do
  @moduledoc "Connects an active Cloud organization to one GitHub App installation."
  import Ecto.Query
  alias Geared.Accounts.{Scope, User}
  alias Geared.{Repo, Tenant}
  alias GearedCloud.{GitHubApp, GitHubInstallation, Organization, Storage}

  def current do
    case lookup() do
      %GitHubInstallation{} = row -> Map.take(row, [:installation_id, :account])
      _ -> nil
    end
  end

  def token do
    case lookup() do
      nil -> :not_installed
      :inactive -> :error
      row -> cached_token(row)
    end
  end

  def repository_task(%{installation_id: id}, page) do
    org_id = Tenant.id()

    fn ->
      with %GitHubInstallation{installation_id: ^id} = row <- lookup(org_id),
           {:ok, token} <- cached_token(row) do
        GitHubApp.repositories(token, page)
      else
        _ -> :error
      end
    end
  end

  defp lookup do
    if org_id = Tenant.id(), do: Tenant.run(nil, fn -> lookup(org_id) end)
  end

  defp lookup(nil), do: nil

  defp lookup(org_id) do
    query =
      from o in active(org_id),
        left_join: i in GitHubInstallation,
        on: i.org_id == o.id,
        select: {o.id, i}

    case Repo.one(query, prefix: "public") do
      {^org_id, row} -> row
      nil -> :inactive
    end
  end

  defp active(org_id) do
    from o in Organization,
      join: s in "organization_storage",
      on: s.org_id == o.id,
      where: o.id == ^org_id and is_nil(o.suspended_at)
  end

  def connect(scope, installation_id, account)
      when is_integer(installation_id) and is_binary(account) do
    with_admin(scope, fn org_id ->
      changeset = GitHubInstallation.changeset(org_id, installation_id, String.trim(account))

      with true <- changeset.valid?,
           {:ok, _} <- Repo.insert(changeset) do
        {:ok, :connected}
      else
        false -> {:error, :invalid}
        {:error, _} -> {:error, :already_connected}
      end
    end)
  end

  def connect(_, _, _), do: {:error, :invalid}

  def disconnect(scope) do
    with_admin(scope, fn org_id ->
      Repo.delete_all(from i in GitHubInstallation, where: i.org_id == ^org_id)
      {:ok, :disconnected}
    end)
  end

  defp with_admin(
         %Scope{
           role: "admin",
           user: %User{role: "admin", confirmed_at: confirmed, id: id, email: email} = user
         } = scope,
         fun
       )
       when not is_nil(confirmed) and is_integer(id) and is_binary(email) do
    with org_id when is_integer(org_id) and org_id > 0 <- Tenant.id(),
         prefix = Storage.prefix(org_id),
         true <- user.__meta__.prefix in [nil, prefix] do
      admin =
        from o in active(org_id),
          join: u in User,
          prefix: ^prefix,
          on: u.id == ^id and u.email == ^email,
          where: u.role == "admin" and not is_nil(u.confirmed_at),
          select: o.name,
          lock: "FOR SHARE"

      Tenant.run(nil, fn ->
        Repo.transact(fn ->
          case Repo.one(admin) do
            name when is_binary(name) and scope.organization_name in [nil, name] -> fun.(org_id)
            _ -> {:error, :forbidden}
          end
        end)
      end)
      |> case do
        {:ok, _} -> :ok
        error -> error
      end
    else
      _ -> {:error, :forbidden}
    end
  end

  defp with_admin(_, _), do: {:error, :forbidden}

  # Keep one token per caller. A replacement gets a new row ID even on reconnect.
  defp cached_token(row) do
    key = {row.org_id, row.installation_id, row.id}
    now = System.system_time(:second)

    case Process.get(__MODULE__) do
      {^key, token, until} when now < until ->
        {:ok, token}

      _ ->
        with {:ok, token, %DateTime{} = expiry} when is_binary(token) and token != "" <-
               GitHubApp.installation_token(row.installation_id),
             seconds = DateTime.to_unix(expiry),
             now = System.system_time(:second),
             true <- seconds > now do
          Process.put(__MODULE__, {key, token, min(now + 300, seconds - 60)})
          {:ok, token}
        else
          _ -> :error
        end
    end
  end
end
