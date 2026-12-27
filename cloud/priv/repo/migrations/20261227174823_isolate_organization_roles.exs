defmodule Geared.Repo.Migrations.IsolateOrganizationRoles do
  use Ecto.Migration

  def up do
    create table(:organization_database_roles, primary_key: false) do
      add :org_id, references(:organization_storage, column: :org_id), primary_key: true
      add :username, :string, null: false
      add :initial_password, :string
    end

    create unique_index(:organization_database_roles, [:username])

    create constraint(:organization_database_roles, :no_stored_password,
             check: "initial_password IS NULL"
           )

    execute """
    CREATE FUNCTION public.create_organization_role() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp
    SET password_encryption = 'scram-sha-256' AS $$
    DECLARE target name := 'geared_org_' || NEW.org_id;
    BEGIN
      IF NEW.username !~ '^geared_org_[a-f0-9]{32}$' OR NEW.initial_password IS NULL THEN
        RAISE EXCEPTION 'Invalid organization credentials';
      END IF;
      EXECUTE format('CREATE ROLE %I LOGIN NOINHERIT PASSWORD %L', NEW.username, NEW.initial_password);
      NEW.initial_password := NULL;
      EXECUTE format('GRANT USAGE ON SCHEMA %I TO %I', target, NEW.username);
      EXECUTE format('GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA %I TO %I', target, NEW.username);
      EXECUTE format('REVOKE ALL ON %I.schema_migrations FROM %I', target, NEW.username);
      EXECUTE format('GRANT USAGE ON ALL SEQUENCES IN SCHEMA %I TO %I', target, NEW.username);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO %I', target, NEW.username);
      EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA %I GRANT USAGE ON SEQUENCES TO %I', target, NEW.username);
      RETURN NEW;
    END $$;
    """

    execute "REVOKE EXECUTE ON FUNCTION public.create_organization_role() FROM PUBLIC"

    execute "CREATE TRIGGER provision_login BEFORE INSERT ON public.organization_database_roles FOR EACH ROW EXECUTE FUNCTION public.create_organization_role()"

    flush()
    Enum.each(GearedCloud.Storage.all_ids(), &GearedCloud.DatabaseRoles.provision!/1)
  end
end
