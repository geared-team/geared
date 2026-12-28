defmodule BrowserSBOM do
  @moduledoc false

  @phoenix [
    {"phoenix", "1.8.19", "LICENSE.md"},
    {"phoenix_html", "4.4.0", "LICENSE"},
    {"phoenix_live_view", "1.2.18", "LICENSE.md"}
  ]
  @fonts [
    {"Azeret Mono", "1.002", "azeret-mono", ~w(latin latin-ext)},
    {"Familjen Grotesk", "2.002", "familjen-grotesk", ~w(latin latin-ext)},
    {"Inter", "4.001;git-9221beed3", "inter", ~w(latin latin-ext)},
    {"Manrope", "4.505", "manrope", ~w(logo)}
  ]
  @icons ~w(apple-touch-icon.png favicon.ico favicon.svg icon-192.png icon-512.png)
  @tailwind "4.3.3"
  @heroicons "2.2.0"
  # Tailwind CSS 4.3.3 and Heroicons 2.2.0 ship identical MIT texts.
  @labs "priv/static/heroicons-LICENSE.txt"
  @morphdom "1f62b767504c60d96b6c6cf9259cc138757803d4"

  def run(output) do
    validate_sources!()
    validate_static!(validate_packages!())

    packages =
      Enum.map(@phoenix, fn {name, version, license} ->
        {name, version, "MIT", "deps/#{name}/#{license}"}
      end) ++
        [
          {"morphdom", "2.7.8", "MIT", "scripts/browser-licenses/morphdom-LICENSE.txt"},
          {"topbar", "3.0.0", "MIT", "priv/static/topbar-LICENSE.txt"},
          {"tailwindcss", @tailwind, "MIT", @labs},
          {"heroicons", @heroicons, "MIT", @labs}
        ]

    fonts =
      for {name, version, slug, _} <- @fonts,
          do: {name, version, "OFL-1.1", "priv/static/fonts/#{slug}-OFL.txt"}

    components =
      for {name, version, license, _} <- packages do
        purl =
          if name == "morphdom",
            do: "pkg:github/steffende/morphdom@#{@morphdom}",
            else: "pkg:npm/#{name}@#{version}"

        Map.merge(component(name, version, license), %{"bom-ref" => purl, purl: purl})
      end

    families =
      for {name, version, slug, variants} <- @fonts do
        files = for variant <- variants, do: file("fonts/#{slug}-#{variant}.woff2", "OFL-1.1")
        Map.put(component(name, version, "OFL-1.1"), :components, files)
      end

    icons = Enum.map(@icons, &file(&1, "FSL-1.1-ALv2"))

    bom = %{
      bomFormat: "CycloneDX",
      specVersion: "1.6",
      version: 1,
      metadata: %{component: %{type: "application", name: "Geared browser assets"}},
      components: components ++ families ++ icons
    }

    notices = [
      "Geared browser assets\n\nGeared icons\n",
      Enum.join(@icons, ", "),
      "\n",
      File.read!("LICENSE"),
      "\nThe Phoenix license also covers the Heroicons plugin.\n",
      "Phoenix LiveView includes SteffenDE/morphdom at #{@morphdom}.\n",
      Enum.map(packages ++ fonts, fn {name, version, license, path} ->
        ["\n\n#{name} #{version} (#{license})\n\n", File.read!(path)]
      end),
      "\n"
    ]

    File.mkdir_p!(output)
    File.write!(Path.join(output, "browser.cdx.json"), [JSON.encode!(bom), "\n"])
    File.write!(Path.join(output, "browser.NOTICES.txt"), notices)
  end

  defp component(name, version, license) do
    %{type: "library", name: name, version: version, licenses: [%{license: %{id: license}}]}
  end

  defp file(path, license) do
    label = if license == "FSL-1.1-ALv2", do: %{name: license}, else: %{id: license}

    %{
      type: "file",
      name: path,
      licenses: [%{license: label}],
      hashes: [%{alg: "SHA-256", content: sha(File.read!("priv/static/" <> path))}]
    }
  end

  defp sha(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

  defp files(dir) do
    Path.wildcard(dir <> "/**/*", match_dot: true) |> Enum.filter(&File.regular?/1) |> Enum.sort()
  end

  defp check!(true, _), do: :ok
  defp check!(false, label), do: raise("Unreviewed browser asset or license: #{label}")

  defp exact!(actual, expected) do
    diff = (actual -- expected) ++ (expected -- actual)
    check!(diff == [], Enum.join(diff, ", "))
  end

  defp validate_sources! do
    for row <- File.stream!("scripts/browser-licenses/SHA256SUMS") do
      [expected, path] = String.split(String.trim_trailing(row), "  ", parts: 2)
      check!(sha(File.read!(path)) == expected, path)
    end

    exact!(files("assets"), ~w(assets/css/app.css assets/css/mobile_tables.css assets/js/app.js
      assets/js/chart_tip.js assets/js/mobile_tables.js assets/vendor/heroicons.js
      assets/vendor/topbar.js assets/tsconfig.json))

    build = if System.get_env("GEARED_EDITION") == "cloud", do: "_build/cloud", else: "_build"
    hooks = Path.wildcard("#{build}/prod/phoenix-colocated/geared/*/*.{js,css}")

    imports =
      for path <- files("assets/js") ++ files("assets/css") ++ hooks,
          line <- File.stream!(path),
          not String.starts_with?(String.trim_leading(line), "//"),
          Regex.match?(~r/\b(import|require)\b|\bexport\b.*\bfrom\b|@plugin|@config/, line),
          do: String.trim(line)

    exact!(imports, [
      ~s(import "phoenix_html"),
      ~s(import {Socket} from "phoenix"),
      ~s(import {LiveSocket} from "phoenix_live_view"),
      ~s(import {hooks as colocatedHooks} from "phoenix-colocated/geared"),
      ~s(import topbar from "../vendor/topbar"),
      ~s(import ChartTip from "./chart_tip"),
      ~s(import MobileTable from "./mobile_tables"),
      ~s|@import "tailwindcss" source(none);|,
      ~s(@import "phoenix-colocated/geared/colocated.css";),
      ~s(@import "./mobile_tables.css";),
      ~s(@plugin "../vendor/heroicons";)
    ])
  end

  defp validate_static!(icons) do
    fonts = for {_, _, slug, variants} <- @fonts, v <- variants, do: "fonts/#{slug}-#{v}.woff2"
    licenses = for {_, _, slug, _} <- @fonts, do: "fonts/#{slug}-OFL.txt"
    expected = @icons ++ fonts ++ licenses ++ ~w(assets/css/app.css assets/js/app.js
      heroicons-LICENSE.txt topbar-LICENSE.txt robots.txt site.webmanifest)
    manifest = "priv/static/cache_manifest.json"

    allowed =
      if File.exists?(manifest) do
        latest = File.read!(manifest) |> JSON.decode!() |> Map.fetch!("latest")
        exact!(Map.keys(latest), expected)

        for {original, digest} <- latest do
          content = File.read!("priv/static/" <> original)

          expected =
            if original == "assets/css/app.css" do
              Enum.reduce(fonts, content, fn font, css ->
                String.replace(css, "/" <> font, "/" <> Map.fetch!(latest, font) <> "?vsn=d")
              end)
            else
              content
            end

          check!(File.read!("priv/static/" <> digest) == expected, digest)
        end

        ["cache_manifest.json" | Map.values(latest)] ++ expected
      else
        expected
      end

    paths = Enum.map(files("priv/static"), &Path.relative_to(&1, "priv/static"))
    exact!(Enum.reject(paths, &String.ends_with?(&1, ".gz")), allowed)

    for path <- paths, String.ends_with?(path, ".gz") do
      original = Path.rootname(path)

      check!(
        original in allowed and
          :zlib.gunzip(File.read!("priv/static/" <> path)) ==
            File.read!("priv/static/" <> original),
        path
      )
    end

    css = File.read!("priv/static/assets/css/app.css")

    check!(
      String.starts_with?(css, "/*! tailwindcss v#{@tailwind} | MIT License |"),
      "Tailwind CSS"
    )

    urls = Regex.scan(~r|url\(["']?([^"')]+)|, css, capture: :all_but_first) |> List.flatten()
    {images, paths} = Enum.split_with(urls, &String.starts_with?(&1, "data:image/svg+xml;utf8,"))
    exact!(paths, Enum.map(fonts, &("/" <> &1)))
    check!(images != [], "missing Heroicons")

    for "data:image/svg+xml;utf8," <> data <- images do
      check!(MapSet.member?(icons, URI.decode(data)), "unknown SVG in app.css")
    end
  end

  defp validate_packages! do
    lock = File.read!("mix.lock")

    for {name, version, _} <- @phoenix do
      check!(String.contains?(lock, ~s|"#{name}": {:hex, :#{name}, "#{version}",|), name)
      {:ok, metadata} = :file.consult("deps/#{name}/hex_metadata.config")
      %{"name" => ^name, "version" => ^version, "licenses" => ["MIT"]} = Map.new(metadata)
    end

    check!(
      String.contains?(
        lock,
        ~s|"heroicons": {:git, "https://github.com/tailwindlabs/heroicons.git", "0435d4ca364a608cc75e2f8683d374e55abbae26", [tag: "v#{@heroicons}"|
      ),
      "Heroicons"
    )

    icons = for path <- files("deps/heroicons/optimized"), do: [path, 0, File.read!(path), 0]

    check!(
      sha(icons) == "37981cbc86ac43b9e8e34238e554d9d527f106b021555480268081b0bdbbea15",
      "Heroicons SVGs"
    )

    check!(
      Regex.match?(
        ~r/config :tailwind,\s+version: "#{Regex.escape(@tailwind)}"/,
        File.read!("config/config.exs")
      ),
      "Tailwind version"
    )

    MapSet.new(icons, fn [_, 0, svg, 0] -> String.replace(svg, ~r/[\r\n]/, "") end)
  end
end

[output] = System.argv()
BrowserSBOM.run(output)
