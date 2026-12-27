defmodule GearedWeb.EditionTest do
  use GearedWeb.ConnCase, async: true

  import Ecto.Query

  test "only Cloud has the operator, invitation and organization routes and tables" do
    cloud? = System.get_env("GEARED_EDITION") == "cloud"

    for path <-
          ~w(/setup/organization /github/callback /operator/requests /operator/organizations /operator/operators /cloud/invitation /cloud/member-invitation /cloud/login /cloud/device /cloud/workos/callback /o /o/acme) do
      found = Phoenix.Router.route_info(GearedWeb.Router, "GET", path, "localhost") != :error
      assert found == cloud?, path
    end

    for table <-
          ~w(cloud_access_requests cloud_operators cloud_invitations member_invitations cloud_login_tokens organizations memberships organization_storage organization_audit_events organization_activity_totals cloud_device_grants organization_status_changes organization_database_roles github_installations github_sync_health tenant_schema_versions) do
      exists =
        Geared.Repo.exists?(
          from t in "tables",
            prefix: "information_schema",
            where: t.table_schema == "public" and t.table_name == ^table
        )

      assert exists == cloud?, table
    end
  end
end
