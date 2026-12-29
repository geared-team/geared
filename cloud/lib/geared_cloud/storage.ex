defmodule GearedCloud.Storage do
  @moduledoc "Routes each approved organization to a dedicated Ecto pool with a fixed PostgreSQL search path."
  import Ecto.Query
  alias Geared.Repo

  def children, do: [GearedCloud.Pools]

  def all_ids, do: Repo.all(from s in "organization_storage", prefix: "public", select: s.org_id)
  def ids, do: Repo.all(active())
  def exists?(id), do: Repo.exists?(from s in active(), where: s.org_id == ^id)

  defp active do
    from s in "organization_storage",
      prefix: "public",
      join: o in GearedCloud.Organization,
      prefix: "public",
      on: o.id == s.org_id,
      where: is_nil(o.suspended_at),
      select: s.org_id
  end

  def provision!(id) do
    # Keep the registry stable until the invitation transaction commits.
    Repo.query!("LOCK TABLE public.organization_storage IN ACCESS SHARE MODE")

    case Repo.query!(
           "SELECT to_regprocedure('public.provision_geared_storage(bigint)') IS NOT NULL"
         ).rows do
      [[true]] ->
        Repo.query!("SELECT public.provision_geared_storage($1)", [id])
        GearedCloud.DatabaseRoles.create_login!(id)

      [[false]] ->
        {1, _} = Repo.insert_all("organization_storage", [%{org_id: id}], prefix: "public")
        GearedCloud.DatabaseRoles.provision!(id)
    end
  end

  def prefix(id) when is_integer(id) and id > 0, do: "geared_org_#{id}"

  if Application.compile_env(:geared, [Geared.Repo, :pool]) == Ecto.Adapters.SQL.Sandbox do
    # Tests share a single transaction, including uncommitted schemas.
    def connect(id) do
      path = if id, do: prefix(id), else: "public"

      Repo.one!(
        from x in "organizations",
          prefix: "public",
          limit: 1,
          select: fragment("set_config('search_path', ?, true)", ^path)
      )
    end

    def restore(id), do: connect(id)
    def release(_), do: :ok
  else
    def connect(nil), do: Repo.put_dynamic_repo(Repo)

    def connect(id) do
      previous = Repo.put_dynamic_repo(Repo)

      try do
        unless exists?(id), do: raise(ArgumentError, "Inactive organization")
      after
        Repo.put_dynamic_repo(previous)
      end

      Repo.put_dynamic_repo(GearedCloud.Pools.checkout(id))
    end

    def restore(_), do: :ok
    def release(id), do: GearedCloud.Pools.release(id)
  end
end
