defmodule Geared.Repo.Migrations.GrantTenantMigrationReads do
  use Ecto.Migration

  def up do
    execute """
    DO $$
    DECLARE
      reader name;
      target name;
    BEGIN
      FOR reader IN
        SELECT grantee FROM information_schema.role_table_grants
        WHERE table_schema = 'public' AND table_name = 'organization_storage'
          AND privilege_type = 'INSERT' AND grantee <> current_user
      LOOP
        EXECUTE format('GRANT SELECT ON public.tenant_schema_versions TO %I', reader);
        FOR target IN SELECT 'geared_org_' || org_id FROM public.organization_storage LOOP
          EXECUTE format('GRANT USAGE ON SCHEMA %I TO %I', target, reader);
          EXECUTE format('GRANT SELECT ON %I.schema_migrations TO %I', target, reader);
        END LOOP;
      END LOOP;
    END $$;
    """

    execute """
    CREATE FUNCTION public.grant_tenant_migration_reads() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
    BEGIN
      EXECUTE format('GRANT SELECT ON %I.schema_migrations TO %I', 'geared_org_' || NEW.org_id, session_user);
      RETURN NEW;
    END $$;
    """

    execute "CREATE TRIGGER version_reads AFTER INSERT ON public.organization_storage FOR EACH ROW EXECUTE FUNCTION public.grant_tenant_migration_reads()"
  end
end
