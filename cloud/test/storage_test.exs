defmodule GearedCloud.StorageTest do
  use Geared.DataCase, async: true

  alias Geared.{Accounts.User, Tenant}
  alias GearedCloud.{Organization, Organizations, Storage}

  test "only approved requests get storage and tenant tables exclude the control plane" do
    owner = %{email: "storage@example.invalid"}
    {:ok, request} = GearedCloud.request(Map.put(owner, :organization, "Storage"), owner)
    assert {:error, :not_approved} = Organizations.reserve(request)
    refute Repo.get_by(Organization, request_id: request.id)
    :ok = GearedCloud.decide(request.id, "approved", owner)
    {:ok, slug} = Organizations.reserve(request)
    org = Repo.get_by!(Organization, slug: slug)

    control =
      ~w(github_installations github_sync_health organization_database_roles tenant_schema_versions organization_audit_events organization_activity_totals cloud_device_grants organization_status_changes organizations organization_storage memberships cloud_waitlist cloud_access_requests
      cloud_operators cloud_invitations member_invitations cloud_login_tokens)

    assert tables(Storage.prefix(org.id)) == tables("public") -- control

    assert_raise RuntimeError, "stop", fn ->
      Tenant.run(org.id, fn ->
        assert Repo.one!(User).email == owner.email
        raise "stop"
      end)
    end

    assert is_nil(Tenant.id())
    refute Repo.get_by(User, email: owner.email)
  end

  test "database logins can read their own users but cannot read another organization or the public users" do
    [first, second] =
      for name <- ["One", "Two"] do
        owner = %{email: "#{name}@example.invalid"}
        {:ok, request} = GearedCloud.request(Map.put(owner, :organization, name), owner)
        :ok = GearedCloud.decide(request.id, "approved", owner)
        {:ok, slug} = Organizations.reserve(request)
        Repo.get_by!(Organization, slug: slug).id
      end

    own = Storage.prefix(first) <> ".users"
    other = Storage.prefix(second) <> ".users"
    versions = Storage.prefix(first) <> ".schema_migrations"

    assert {true, false, false, false, false} =
             Repo.one!(
               from r in "organization_database_roles",
                 where: r.org_id == ^first,
                 select:
                   {fragment("has_table_privilege(?, ?, 'SELECT')", r.username, ^own),
                    fragment("has_table_privilege(?, ?, 'SELECT')", r.username, ^other),
                    fragment("has_table_privilege(?, 'public.users', 'SELECT')", r.username),
                    fragment(
                      "has_table_privilege(?, ?, 'INSERT, UPDATE, DELETE')",
                      r.username,
                      ^versions
                    ),
                    fragment(
                      "has_function_privilege(?, 'public.create_organization_role(bigint,text,text)', 'EXECUTE')",
                      r.username
                    )}
             )
  end

  defp tables(schema) do
    Repo.all(
      from t in "tables",
        prefix: "information_schema",
        where: t.table_schema == ^schema and t.table_type == "BASE TABLE",
        order_by: t.table_name,
        select: t.table_name
    )
  end
end
