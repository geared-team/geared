defmodule Geared.Repo.Baseline do
  @moduledoc "Install the v0.2.0 schema in an empty database under the Ecto migration lock."
  use Ecto.Migration
  alias Geared.Repo

  @version 20_261_228_225_354

  def version, do: @version

  def install(paths, opts) do
    if opts[:all] && !opts[:prefix] && !opts[:skip_table_creation] &&
         standard_paths?(paths) && Ecto.Migrator.migrated_versions(Repo) == [] do
      Ecto.Migrator.up(Repo, @version, __MODULE__, log: false)
    end
  end

  defp standard_paths?(paths) do
    source =
      if Application.fetch_env!(:geared, :cloud),
        do: ["priv/repo/migrations", "cloud/priv/repo/migrations"],
        else: ["priv/repo/migrations"]

    paths == Repo.migration_paths() or Enum.map(paths, &Path.relative_to_cwd/1) == source
  end

  def up do
    if repo().exists?("schema_migrations") do
      raise "Another migration started. Retry the upgrade."
    end

    structure =
      Repo.migration_paths() |> List.last() |> Path.dirname() |> Path.join("baseline.sql")

    for statement <- String.split(File.read!(structure), "\n-- next statement\n") do
      execute(statement)
    end
  end
end
