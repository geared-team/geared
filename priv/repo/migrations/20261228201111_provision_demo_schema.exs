defmodule Geared.Repo.Migrations.ProvisionDemoSchema do
  use Ecto.Migration

  @tables ~w(annotations budget_changes direct_deliveries events holiday_settings ingest_tokens
    instance_audit instance_settings integration_settings maintenance_runs
    metric_points notify_sent notify_settings otlp_payloads person_page_views
    practice_helpers pruned_session_owners pull_requests retention_settings
    rollup_changes rollup_queue rollup_state seats session_contexts session_days
    session_devices session_facts session_hour_decisions session_hour_health
    session_hour_models session_hour_prompts session_hour_sources session_hour_tools
    session_hours session_savings session_skills session_spans session_turns
    team_members teams turn_labels users users_tokens)

  # Drop the tables together so their foreign keys do not require CASCADE.
  # PostgreSQL must reject the refresh if another schema depends on them.
  @clear """
  DECLARE
    objects text;
  BEGIN
    DROP FUNCTION IF EXISTS geared_demo.reset_data();
    SELECT string_agg(format('geared_demo.%I', tablename), ', ') INTO objects
      FROM pg_catalog.pg_tables WHERE schemaname = 'geared_demo';
    IF objects IS NOT NULL THEN
      EXECUTE 'DROP TABLE ' || objects;
    END IF;
    SELECT string_agg(format('geared_demo.%I', sequencename), ', ') INTO objects
      FROM pg_catalog.pg_sequences WHERE schemaname = 'geared_demo';
    IF objects IS NOT NULL THEN
      EXECUTE 'DROP SEQUENCE ' || objects;
    END IF;
  END;
  """

  def up do
    unless Application.fetch_env!(:geared, :cloud) do
      # Fail before the first refresh if another application owns this schema.
      execute "CREATE SCHEMA geared_demo"

      execute """
      CREATE FUNCTION public.refresh_geared_demo() RETURNS void
      LANGUAGE plpgsql SET search_path = pg_catalog AS $$
      DECLARE
        tables text[] := ARRAY(
          SELECT tablename FROM pg_tables
          WHERE schemaname = 'public' AND tablename = ANY('{#{Enum.join(@tables, ",")}}'::name[])
          ORDER BY tablename
        );
        reset_tables text;
        tab name;
        col record;
        fk record;
      BEGIN
        #{@clear}

        FOREACH tab IN ARRAY tables LOOP
          EXECUTE format('CREATE TABLE geared_demo.%I (LIKE public.%I INCLUDING ALL)', tab, tab);
        END LOOP;

        -- LIKE keeps the original sequence references. Both rollup queues must share one sequence.
        FOR col IN
          SELECT t.relname AS tab, a.attname AS attr, s.relname AS seq
          FROM pg_attrdef d
          JOIN pg_class t ON t.oid = d.adrelid
          JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = d.adnum
          JOIN pg_depend dep ON dep.classid = 'pg_attrdef'::regclass AND dep.objid = d.oid
          JOIN pg_class s ON dep.refclassid = 'pg_class'::regclass AND s.oid = dep.refobjid
          WHERE t.relnamespace = 'geared_demo'::regnamespace AND s.relkind = 'S'
        LOOP
          EXECUTE format('CREATE SEQUENCE IF NOT EXISTS geared_demo.%I', col.seq);
          EXECUTE format('ALTER TABLE geared_demo.%I ALTER COLUMN %I SET DEFAULT nextval(%L)',
                         col.tab, col.attr, format('geared_demo.%I', col.seq));
        END LOOP;

        FOR fk IN
          SELECT c.relname, k.conname, pg_get_constraintdef(k.oid) AS definition
          FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid
          WHERE c.relnamespace = 'public'::regnamespace AND k.contype = 'f'
            AND c.relname = ANY(tables)
            AND k.confrelid IN (
              SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = ANY(tables)
            )
        LOOP
          EXECUTE format('ALTER TABLE geared_demo.%I ADD CONSTRAINT %I %s',
                         fk.relname, fk.conname,
                         replace(fk.definition, 'REFERENCES public.', 'REFERENCES geared_demo.'));
        END LOOP;

        IF 'rollup_state' = ANY(tables) THEN
          INSERT INTO geared_demo.rollup_state (id, version, signals_ready) VALUES (1, 2, true);
        END IF;

        CREATE TABLE geared_demo.demo_state (id integer PRIMARY KEY, generated_on date);
        INSERT INTO geared_demo.demo_state (id) VALUES (1);

        SELECT string_agg(format('geared_demo.%I', t), ', ') INTO reset_tables
          FROM unnest(tables) t WHERE t <> 'rollup_state';

        EXECUTE format('CREATE FUNCTION geared_demo.reset_data() RETURNS void
                        LANGUAGE sql SET search_path = pg_catalog AS %L',
                       'TRUNCATE TABLE ' || reset_tables);
      END $$;
      """

      execute "REVOKE EXECUTE ON FUNCTION public.refresh_geared_demo() FROM PUBLIC"
      execute "SELECT public.refresh_geared_demo()"
    end
  end

  def down do
    unless Application.fetch_env!(:geared, :cloud) do
      execute "DROP FUNCTION public.refresh_geared_demo()"
      execute "DO $$ #{@clear} $$"
      execute "DROP SCHEMA geared_demo"
    end
  end
end
