# Run with MIX_ENV=test mix run --no-start scripts/test/structure.exs [--write | --upgrade].
alias Geared.Repo

:test = Mix.env()
cloud? = Application.fetch_env!(:geared, :cloud)
path = if cloud?, do: "cloud/priv/repo/baseline.sql", else: "priv/repo/baseline.sql"
version = Geared.Repo.Baseline.version()

{:ok, _} = Application.ensure_all_started(:ecto_sql)
{:ok, _} = Application.ensure_all_started(:postgrex)

with_database = fn run ->
  database = "geared_structure_" <> Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
  config = Keyword.merge(Repo.config(), database: database, pool: DBConnection.ConnectionPool)
  Application.put_env(:geared, Repo, config)
  :ok = Ecto.Adapters.Postgres.storage_up(config)

  try do
    {:ok, result, _} = Ecto.Migrator.with_repo(Repo, fn _ -> run.(database) end)
    result
  after
    :ok = Ecto.Adapters.Postgres.storage_down(config)
  end
end

dump = fn database, options ->
  args =
    ["-U", "postgres", "-d", database, "--schema-only", "--no-owner", "--no-comments"] ++ options

  {sql, 0} =
    case System.get_env("POSTGRES_CONTAINER") do
      nil ->
        System.cmd("pg_dump", ["-h", "localhost" | args],
          env: [{"PGPASSWORD", Repo.config()[:password]}]
        )

      container ->
        System.cmd("docker", ["exec", container, "pg_dump" | args])
    end

  sql
  |> String.replace(~r/^\\(?:un)?restrict .*$/m, "")
  |> String.replace(~r/^SET default_(?:tablespace|table_access_method) = .*$/m, "")
  |> String.split(~r/^--\n-- (?:Name: .*|PostgreSQL database dump complete)\n--$/m)
  |> tl()
  |> Enum.map(&String.trim/1)
  |> Enum.reject(&(&1 == ""))
  |> Enum.join("\n\n-- next statement\n")
  |> Kernel.<>("\n")
end

case System.argv() do
  ["--upgrade"] when cloud? ->
    Code.require_file("cloud_upgrade.exs", __DIR__)
    with_database.(fn database -> GearedCloud.UpgradeCheck.run(database) end)

  ["--write"] ->
    with_database.(fn database ->
      Repo.migrate(Repo, Repo.migration_paths(), :up, to: version, log: false)
      # A managed database can provide citext in another schema on the search path.
      sql =
        dump.(database, ["-N", "geared_demo", "-T", "public.schema_migrations"])
        |> String.replace("public.citext", "citext")

      # Keep the original IN predicates. Reloading the array casts from pg_dump changes the expression tree.
      sql =
        Regex.replace(
          ~r/\((\w+)\)::text = ANY \(\(ARRAY\[((?:'\w+'::character varying,? ?)+)\]\)::text\[\]\)/,
          sql,
          fn _, field, values ->
            field <> " IN (" <> String.replace(values, "::character varying", "") <> ")"
          end
        )

      # LIKE assigns suffixes to indexes on the same columns in creation order.
      order =
        Repo.query!(
          "SELECT relname FROM pg_class WHERE relkind = 'i' AND relnamespace = 'public'::regnamespace ORDER BY oid"
        ).rows

      parts = String.split(sql, "\n\n-- next statement\n")
      {indexes, rest} = Enum.split_with(parts, &String.starts_with?(&1, "CREATE INDEX "))

      indexes =
        Enum.sort_by(indexes, fn statement ->
          name = Enum.at(String.split(statement, " ", parts: 4), 2)
          Enum.find_index(order, &(&1 == [name]))
        end)

      sql = Enum.join(rest ++ indexes, "\n\n-- next statement\n")

      [^version | older] = Enum.sort(Ecto.Migrator.migrated_versions(Repo), :desc)
      versions = Enum.map_join(Enum.reverse(older), ",\n", &"  (#{&1}, now())")

      initial =
        if cloud? do
          [
            "INSERT INTO public.organizations (name, slug, inserted_at, updated_at) VALUES ('Original organization', 'original', now(), now());"
          ]
        else
          ["CREATE SCHEMA geared_demo;", "SELECT public.refresh_geared_demo();"]
        end

      statements =
        [sql, "INSERT INTO public.rollup_state (id) VALUES (1);" | initial] ++
          ["INSERT INTO public.schema_migrations (version, inserted_at) VALUES\n#{versions};"]

      File.write!(path, Enum.join(statements, "\n-- next statement\n") <> "\n")
    end)

  [] ->
    import Ecto.Query

    snapshot = fn opts ->
      with_database.(fn database ->
        applied = Repo.migrate(Repo, Repo.migration_paths(), :up, opts)

        if opts[:all] && version in applied,
          do: raise("The fresh installation skipped the baseline")

        [] = Repo.migrate(Repo, Repo.migration_paths(), :up, all: true, log: false)
        true = Geared.Operations.ready?()
        versions = Ecto.Migrator.migrated_versions(Repo) |> Enum.sort()
        initial = Repo.all("rollup_state" |> select([s], {s.id, s.version, s.signals_ready}))

        edition =
          if cloud? do
            {Repo.all(from o in "organizations", select: {o.id, o.slug, o.name}),
             Repo.all(
               from t in "tenant_schema_versions",
                 order_by: t.version,
                 select: {t.version, t.shared}
             )}
          else
            Repo.all(
              from d in "demo_state", prefix: "geared_demo", select: {d.id, d.generated_on}
            )
          end

        {dump.(database, []), versions, initial, edition}
      end)
    end

    historical = snapshot.(to: 99_999_999_999_999, log: false)
    current = snapshot.(all: true, log: false)

    unless current == historical,
      do: raise("The fresh installation differs from the migration history")

    IO.puts("Verified #{path} against #{length(elem(current, 1))} migrations.")
end
