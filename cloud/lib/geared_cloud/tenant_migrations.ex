defmodule GearedCloud.TenantMigrations do
  @moduledoc "Applies shared migrations to each registered organization after the public upgrade."

  import Ecto.Query
  alias Geared.Repo
  alias GearedCloud.Storage

  @baseline 20_261_227_030_710
  @tracking 20_261_227_174_647

  def migrate(paths \\ Repo.migration_paths(), opts \\ [all: true]) do
    if opts[:prefix],
      do: raise(ArgumentError, "Cloud migrations select each prefix automatically")

    migrated = Ecto.Migrator.run(Repo, paths, :up, opts)
    applied = versions("public")

    if @tracking in applied do
      shared = Map.take(shared_files(paths), applied)
      publish(applied, Map.keys(shared))
      upgrade(shared, opts)
    end

    migrated
  end

  defp publish(applied, shared) do
    rows = for version <- applied, do: %{version: version, shared: version in shared}

    Repo.insert_all("tenant_schema_versions", rows,
      prefix: "public",
      on_conflict: :nothing,
      log: false
    )
  end

  defp upgrade(files, opts) do
    prefixes = Storage.all_ids() |> Enum.sort() |> Enum.map(&Storage.prefix/1)
    required = Map.keys(files)

    pending =
      prefixes
      |> Enum.flat_map(&(required -- versions(&1)))
      |> Enum.uniq()
      |> Enum.map(fn version ->
        modules = Code.compile_file(Map.fetch!(files, version))

        {module, _} =
          Enum.find(modules, fn {mod, _} -> function_exported?(mod, :__migration__, 0) end)

        {version, module}
      end)

    for prefix <- prefixes, pending != [] do
      Ecto.Migrator.run(
        Repo,
        pending,
        :up,
        [prefix: prefix, all: true, skip_table_creation: true] ++ opts
      )
    end
  end

  def ready? do
    published =
      from(v in "tenant_schema_versions", prefix: "public", select: {v.version, v.shared})
      |> Repo.all(log: false, timeout: 1_000, queue: false)
      |> Map.new()

    required = for {version, true} <- published, do: version

    Enum.sort(versions("public")) == Enum.sort(Map.keys(published)) and
      Enum.all?(Storage.all_ids(), fn id -> required -- versions(Storage.prefix(id)) == [] end)
  end

  defp versions(prefix) do
    Repo.all(from(m in "schema_migrations", select: m.version),
      prefix: prefix,
      log: false,
      timeout: 1_000
    )
  end

  defp shared_files([core]) do
    cloud = File.read!(Path.join(core, "cloud_files")) |> String.split("\n")
    shared_files(core, File.ls!(core) -- cloud)
  end

  defp shared_files([core | _]), do: shared_files(core, File.ls!(core))

  defp shared_files(core, files) do
    for file <- files,
        Path.extname(file) == ".exs",
        {version, "_" <> _} <- [Integer.parse(file)],
        version > @baseline,
        into: %{},
        do: {version, Path.join(core, file)}
  end
end
