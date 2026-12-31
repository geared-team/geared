%{
  configs: [
    %{
      name: "default",
      files: %{
        included: [
          "lib/",
          "cloud/lib/",
          "test/",
          "cloud/test/",
          "config/",
          "scripts/",
          "priv/repo/",
          "cloud/priv/repo/",
          "docs/research/",
          ".credo.exs",
          ".formatter.exs",
          "priv/repo/migrations/.formatter.exs",
          "cloud/priv/repo/migrations/.formatter.exs",
          "mix.exs"
        ]
      },
      plugins: [{ExSlop, []}]
    }
  ]
}
