defmodule Geared.Repo do
  use Ecto.Repo,
    otp_app: :geared,
    adapter: Ecto.Adapters.Postgres

  # A packaged release merges the Cloud migrations into the core directory.
  def migration_paths do
    core = Ecto.Migrator.migrations_path(__MODULE__)

    if Application.fetch_env!(:geared, :cloud) and is_nil(System.get_env("RELEASE_ROOT")) do
      [core, Path.expand("../../cloud/priv/repo/migrations", __DIR__)]
    else
      [core]
    end
  end

  def migrate(__MODULE__, paths, :up, opts) do
    Geared.Repo.Baseline.install(paths, opts)
    migrate_pending(paths, opts)
  end

  if Application.compile_env(:geared, :cloud) do
    defp migrate_pending(paths, opts) do
      GearedCloud.TenantMigrations.migrate(paths, opts)
    end
  else
    defp migrate_pending(paths, opts) do
      migrated = Ecto.Migrator.run(__MODULE__, paths, :up, opts)

      # The first migration builds the sample tables. Rebuild them once after later upgrades.
      if is_nil(opts[:prefix]) and Enum.any?(migrated, &(&1 > 20_261_228_201_111)) do
        query!("SELECT public.refresh_geared_demo()", [], timeout: :infinity)
      end

      migrated
    end
  end
end
