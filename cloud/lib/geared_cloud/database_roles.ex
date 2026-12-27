defmodule GearedCloud.DatabaseRoles do
  @moduledoc "Creates a distinct PostgreSQL login for each Cloud organization."
  import Ecto.Query
  alias Geared.Repo

  def provision!(id) do
    user = "geared_org_" <> Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)
    row = %{org_id: id, username: user, initial_password: password(user)}
    {1, _} = Repo.insert_all("organization_database_roles", [row], prefix: "public", log: false)
    :ok
  end

  def pool_options(id) do
    user =
      Repo.one!(
        from r in "organization_database_roles",
          prefix: "public",
          where: r.org_id == ^id,
          select: r.username
      )

    base = Repo.config()
    params = Keyword.put(base[:parameters] || [], :search_path, GearedCloud.Storage.prefix(id))

    base
    |> Keyword.take([:hostname, :port, :database, :socket_dir, :ssl, :socket_options])
    |> Keyword.merge(
      name: nil,
      url: nil,
      username: user,
      password: password(user),
      parameters: params,
      pool_size: 2,
      pool_count: 1
    )
  end

  defp password(user) do
    key = Application.fetch_env!(:geared, GearedWeb.Endpoint) |> Keyword.fetch!(:secret_key_base)

    Plug.Crypto.KeyGenerator.generate(key, "geared/cloud/database/" <> user)
    |> Base.url_encode64(padding: false)
  end
end
