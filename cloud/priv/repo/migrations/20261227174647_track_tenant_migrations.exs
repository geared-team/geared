defmodule Geared.Repo.Migrations.TrackTenantMigrations do
  use Ecto.Migration

  def up do
    create table(:tenant_schema_versions, primary_key: false) do
      add :version, :bigint, primary_key: true
      add :shared, :boolean, null: false
    end

    execute """
    CREATE FUNCTION public.initialize_tenant_versions(target name) RETURNS void
    LANGUAGE plpgsql SET search_path = pg_catalog AS $$
    BEGIN
      EXECUTE format('CREATE TABLE %I.schema_migrations (LIKE public.schema_migrations INCLUDING ALL)', target);
      EXECUTE format('INSERT INTO %I.schema_migrations (version, inserted_at)
                      SELECT version, now() FROM public.tenant_schema_versions WHERE shared', target);
    END $$;
    """

    execute "REVOKE EXECUTE ON FUNCTION public.initialize_tenant_versions(name) FROM PUBLIC"

    execute """
    DO $$
    DECLARE org record;
    BEGIN
      FOR org IN SELECT org_id FROM public.organization_storage LOOP
        PERFORM public.initialize_tenant_versions(('geared_org_' || org.org_id)::name);
      END LOOP;
    END $$;
    """

    execute """
    CREATE FUNCTION public.track_tenant_versions() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
    BEGIN
      IF TG_WHEN = 'BEFORE' THEN
        LOCK TABLE public.schema_migrations IN SHARE MODE;
        IF EXISTS (
          SELECT FROM public.schema_migrations FULL JOIN public.tenant_schema_versions USING (version)
          WHERE schema_migrations.version IS NULL OR tenant_schema_versions.version IS NULL
        ) THEN
          RAISE EXCEPTION 'Finish the Cloud migrations before provisioning storage';
        END IF;
      ELSE
        PERFORM public.initialize_tenant_versions(('geared_org_' || NEW.org_id)::name);
      END IF;
      RETURN NEW;
    END $$;
    """

    execute "CREATE TRIGGER check_versions BEFORE INSERT ON public.organization_storage FOR EACH ROW EXECUTE FUNCTION public.track_tenant_versions()"

    execute "CREATE TRIGGER track_versions AFTER INSERT ON public.organization_storage FOR EACH ROW EXECUTE FUNCTION public.track_tenant_versions()"
  end
end
