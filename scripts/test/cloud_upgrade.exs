defmodule GearedCloud.UpgradeCheck do
  import Ecto.Query
  alias Geared.{Accounts.User, Activity.Event, Repo}
  alias GearedCloud.{DatabaseRoles, Membership, Organization, Organizations, Storage}

  def run("geared_structure_" <> _ = database) do
    [[^database]] = Repo.query!("SELECT current_database()").rows
    paths = Repo.migration_paths()
    Repo.migrate(Repo, paths, :up, to: 20_261_228_225_354, log: false)
    role = "upgrade_" <> Base.encode16(:crypto.strong_rand_bytes(10), case: :lower)
    Repo.query!("CREATE ROLE #{role}")

    try do
      Repo.query!("GRANT USAGE ON SCHEMA public TO #{role}")
      Repo.query!("GRANT SELECT ON ALL TABLES IN SCHEMA public TO #{role}")
      Repo.query!("GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO #{role}")
      Repo.query!("GRANT INSERT ON public.organizations, public.memberships,
        public.organization_storage, public.organization_database_roles TO #{role}")

      old = for name <- ["active", "suspended"], do: seed(name)
      Repo.migrate(Repo, paths, :up, all: true, log: false)
      [] = Repo.migrate(Repo, paths, :up, all: true, log: false)

      for {id, email, login, event} <- old do
        prefix = Storage.prefix(id)
        ^login = DatabaseRoles.pool_options(id)[:username]
        %User{email: ^email, role: "admin"} = Repo.one!(User, prefix: prefix)
        ^event = Repo.one!(Event, prefix: prefix)
      end

      [{active, _, _, _}, {suspended, _, _, _}] = old
      true = Storage.exists?(active)
      false = Storage.exists?(suspended)
      request = approved("new")

      {:ok, slug} =
        Repo.transact(fn ->
          Repo.query!("SET LOCAL SESSION AUTHORIZATION #{role}")
          [[false, false]] = Repo.query!("SELECT
            has_table_privilege('public.organization_storage', 'INSERT'),
            has_table_privilege('public.organization_database_roles', 'INSERT')").rows
          Organizations.reserve(request)
        end)

      id = Repo.get_by!(Organization, slug: slug).id
      false = Repo.exists?(Event, prefix: Storage.prefix(id))
      true = Geared.Operations.ready?()

      IO.puts(
        "Verified active and suspended organizations and registration after the Cloud upgrade."
      )
    after
      users = Repo.all(from r in "organization_database_roles", select: r.username)

      for user <- [role | users] do
        unless user == role or Regex.match?(~r/^geared_org_[a-f0-9]{32}$/, user),
          do: raise("Unexpected test role")

        Repo.query!("DROP OWNED BY " <> user)
        Repo.query!("DROP ROLE " <> user)
      end
    end
  end

  defp approved(name) do
    actor = %{email: name <> "@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(actor, :organization, name), actor)
    :ok = GearedCloud.decide(request.id, "approved", actor)
    request
  end

  # Reproduce v0.2.0 writes before the explicit provisioning functions exist.
  defp seed(name) do
    request = approved(name)
    now = DateTime.utc_now(:second)

    org =
      Repo.insert!(%Organization{
        name: name,
        slug: name,
        request_id: request.id,
        suspended_at: if(name == "suspended", do: now)
      })

    prefix = Storage.prefix(org.id)
    Repo.insert!(%Membership{org_id: org.id, role: "owner", email: request.email})
    Repo.insert_all("organization_storage", [%{org_id: org.id}])
    DatabaseRoles.provision!(org.id)
    Repo.insert!(%User{email: request.email, role: "admin", confirmed_at: now}, prefix: prefix)

    event =
      Repo.insert!(
        %Event{
          name: "turn",
          agent: "codex",
          session_id: "shared-id",
          time: DateTime.utc_now(),
          attributes: %{"team" => name}
        },
        prefix: prefix
      )

    {org.id, request.email, DatabaseRoles.pool_options(org.id)[:username], event}
  end
end
