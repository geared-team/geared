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

  if Application.compile_env(:geared, :cloud) do
    def migrate(__MODULE__, paths, :up, opts) do
      GearedCloud.TenantMigrations.migrate(paths, opts)
    end
  else
    def migrate(repo, paths, :up, opts) do
      Ecto.Migrator.run(repo, paths, :up, opts)
    end
  end
end
