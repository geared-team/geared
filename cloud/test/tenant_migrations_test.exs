defmodule GearedCloud.TenantMigrationsTest do
  use Geared.DataCase, async: false

  alias Geared.Operations
  alias GearedCloud.{Organization, Organizations, Storage, TenantMigrations}

  @version 20_990_101_000_000

  test "the provisioning login can read tenant versions without write access" do
    role = provisioning_role()

    owner = %{email: "reader@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(owner, :organization, "Reader"), owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    org = Repo.insert!(%Organization{name: "Reader", slug: "reader", request_id: request.id})

    Repo.query!("SET LOCAL SESSION AUTHORIZATION #{role}")
    Storage.provision!(org.id)
    GearedCloud.DatabaseRoles.create_login!(org.id)
    assert Operations.ready?()
    table = Storage.prefix(org.id) <> ".schema_migrations"

    refute Repo.one!(
             from s in "organization_storage",
               where: s.org_id == ^org.id,
               select: fragment("has_table_privilege(?, 'INSERT, UPDATE, DELETE')", ^table)
           )
  end

  test "a failed owner insert rolls back the organization, schema and login" do
    role = provisioning_role()
    Repo.query!("GRANT INSERT ON public.organizations TO #{role}")
    Repo.query!("GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO #{role}")
    owner = %{email: "rollback@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(owner, :organization, "Rollback"), owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    Repo.query!("SET LOCAL SESSION AUTHORIZATION #{role}")

    before = logins()
    error = assert_raise Postgrex.Error, fn -> Organizations.reserve(request) end
    assert error.postgres.code == :insufficient_privilege
    assert error.postgres.message =~ "memberships"

    [[id]] =
      Repo.query!("SELECT currval(pg_get_serial_sequence('public.organizations', 'id'))").rows

    refute Repo.get(Organization, id)
    refute Repo.exists?(from s in "pg_namespace", where: s.nspname == ^Storage.prefix(id))
    assert logins() == before
  end

  defp logins do
    Repo.all(
      from r in "pg_roles",
        where: like(r.rolname, "geared_org_%"),
        order_by: r.rolname,
        select: r.rolname
    )
  end

  defp provisioning_role do
    role = "reader_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    Repo.query!("CREATE ROLE #{role}")
    Repo.query!("GRANT USAGE ON SCHEMA public TO #{role}")
    Repo.query!("GRANT SELECT ON ALL TABLES IN SCHEMA public TO #{role}")
    Repo.query!("GRANT EXECUTE ON FUNCTION public.provision_geared_storage(bigint) TO #{role}")

    Repo.query!(
      "GRANT EXECUTE ON FUNCTION public.create_organization_role(bigint, text, text) TO #{role}"
    )

    role
  end

  @tag :tmp_dir
  test "retry upgrades only pending schemas and new organizations inherit the upgrade", %{
    tmp_dir: dir
  } do
    first = provision("first")
    suspended = provision("suspended")
    Repo.update!(change(suspended, suspended_at: DateTime.utc_now(:second)))

    # The public migration, tenant upgrade and retry each compile the same file.
    File.write!(Path.join(dir, "#{@version}_add_test_column.exs"), """
    module = Module.concat(GearedCloud, "AddTestColumn\#{System.unique_integer([:positive])}")

    defmodule module do
      use Ecto.Migration

      def up do
        if prefix() == "#{Storage.prefix(suspended.id)}" and repo().get!(GearedCloud.Organization, #{suspended.id}).name == "suspended" do
          raise "tenant unavailable"
        end

        alter table(:users) do
          add :upgrade_test, :integer
        end
      end
    end
    """)

    File.write!(Path.join(dir, "cloud_files"), "")
    assert Operations.ready?()

    # The SQL sandbox shares one connection. Ecto takes a second connection for the migration lock.
    opts = [all: true, log: false, migration_lock: false]

    assert_raise RuntimeError, "tenant unavailable", fn ->
      TenantMigrations.migrate([dir], opts)
    end

    refute Operations.ready?()
    assert upgraded?(first)
    refute upgraded?(suspended)
    Repo.update!(change(suspended, name: "repaired"))
    assert [] = TenantMigrations.migrate([dir], opts)
    assert Operations.ready?()

    for org <- [first, suspended, provision("new")] do
      assert upgraded?(org)

      assert Repo.one(from(u in "users", select: u.upgrade_test), prefix: Storage.prefix(org.id)) ==
               nil
    end

    assert [] = TenantMigrations.migrate([dir], opts)
  end

  defp upgraded?(org) do
    Repo.exists?(from(v in "schema_migrations", where: v.version == @version),
      prefix: Storage.prefix(org.id)
    )
  end

  defp provision(name) do
    owner = %{email: "#{name}@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(owner, :organization, name), owner)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    Repo.get_by!(Organization, slug: slug)
  end
end
