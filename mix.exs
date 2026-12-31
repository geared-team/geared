defmodule Geared.MixProject do
  use Mix.Project

  def project do
    check_otp!()

    cloud? =
      case System.get_env("GEARED_EDITION", "community") do
        "community" ->
          false

        "cloud" ->
          true

        other ->
          Mix.raise("Expected GEARED_EDITION to be community or cloud, got: #{inspect(other)}")
      end

    [
      app: :geared,
      version: "0.2.0",
      elixir: "~> 1.20",
      geared_cloud: cloud?,
      build_path: if(cloud?, do: "_build/cloud", else: "_build"),
      releases: [
        geared: [
          steps:
            [:assemble, &copy_notices/1] ++ if(cloud?, do: [&copy_cloud_migrations/1], else: [])
        ]
      ],
      test_paths: if(cloud?, do: ["test", "cloud/test"], else: ["test"]),
      elixirc_paths: elixirc_paths(Mix.env()) ++ if(cloud?, do: ["cloud/lib"], else: []),
      start_permanent: Mix.env() == :prod,
      aliases: migration_aliases(cloud?) ++ aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  defp check_otp! do
    file = "#{:code.root_dir()}/releases/#{System.otp_release()}/OTP_VERSION"

    with {:ok, version} <- File.read(file),
         [release] <- Regex.run(~r/^\d+(?:\.\d+)*/, version),
         true <- Enum.map(String.split(release, "."), &String.to_integer/1) >= [29, 2, 1] do
      :ok
    else
      _ -> Mix.raise("Geared requires Erlang/OTP 29.2.1 or later. Check #{file}.")
    end
  end

  defp migration_aliases(cloud?) do
    paths =
      if cloud?,
        do: "--migrations-path priv/repo/migrations --migrations-path cloud/priv/repo/migrations",
        else: ""

    [
      "ecto.migrate": fn args ->
        Mix.Task.run("loadpaths")
        Mix.Tasks.Ecto.Migrate.run(String.split(paths) ++ args, &Geared.Repo.migrate/4)
      end
    ] ++ cloud_paths(paths)
  end

  defp cloud_paths(""), do: []

  defp cloud_paths(paths) do
    ["ecto.rollback": ["ecto.rollback #{paths}"], "ecto.migrations": ["ecto.migrations #{paths}"]]
  end

  defp copy_notices(release) do
    File.cp!("LICENSE", Path.join(release.path, "LICENSE"))
    File.cp!("NOTICE", Path.join(release.path, "NOTICE"))
    release
  end

  defp copy_cloud_migrations(release) do
    File.mkdir_p!(Path.join(release.path, "cloud"))
    File.cp!("cloud/LICENSE", Path.join(release.path, "cloud/LICENSE"))
    path = Path.join(release.path, "lib/geared-#{release.version}/priv/repo/migrations")

    File.write!(
      Path.join(path, "cloud_files"),
      Enum.join(File.ls!("cloud/priv/repo/migrations"), "\n")
    )

    File.cp!("cloud/priv/repo/baseline.sql", Path.join(Path.dirname(path), "baseline.sql"))
    File.cp_r!("cloud/priv/repo/migrations", path)
    release
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Geared.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:swoosh, "~> 1.19"},
      {:gen_smtp, "~> 1.3"},
      {:phoenix, "~> 1.8.17"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, ">= 0.0.0"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:credo, "~> 1.7.19", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4.5", only: [:dev, :test], runtime: false},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:req, "~> 0.5"},
      {:oidcc, "~> 3.9.2"},
      {:dns_cluster, "~> 0.3.1"},
      {:bandit, "~> 1.5"},
      {:dayoff, "~> 0.2"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp test_editions(editions, args) do
    failures =
      for edition <- editions, reduce: [] do
        failed ->
          Mix.shell().info("Testing Geared #{edition}")

          case System.cmd("mix", ["test" | args],
                 env: [
                   {"GEARED_EDITION", edition},
                   {"GEARED_TEST_CHILD", "1"},
                   {"MIX_ENV", "test"}
                 ],
                 into: IO.stream(),
                 stderr_to_stdout: true
               ) do
            {_, 0} -> failed
            _ -> [edition | failed]
          end
      end

    if failures != [], do: Mix.raise("Tests failed for #{Enum.join(failures, ", ")}")
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      "test.community": [&test_editions(["community"], &1)],
      "test.cloud": [&test_editions(["cloud"], &1)],
      test:
        if(System.get_env("GEARED_TEST_CHILD") == "1",
          do: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
          else: [&test_editions(~w(community cloud), &1)]
        ),
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind geared", "esbuild geared"],
      "assets.deploy": [
        "tailwind geared --minify",
        "esbuild geared --minify",
        "phx.digest"
      ],
      "lint.ci": [
        "credo suggest --strict --only ExSlop.Check.(Refactor|Readability)|ExSlop.Check.Warning.(BlanketRescue|RescueWithoutReraise|RepoAllThenFilter|QueryInEnumMap|GenserverAsKvStore|DualKeyAccess)|Credo.Check.Warning.(Unused|BoolOperationOnSameValues)",
        "xref graph --format cycles --label compile --min-cycle-label 2 --fail-above 0"
      ],
      precommit: ["compile --warnings-as-errors", "deps.unlock --unused", "format", "test"]
    ]
  end
end
