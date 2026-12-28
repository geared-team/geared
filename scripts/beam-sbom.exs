defmodule BeamInventory do
  @otp ~w(asn1 compiler crypto inets kernel public_key runtime_tools sasl ssl stdlib xmerl)
  @elixir ~w(eex elixir iex logger)
  @allowed ~w(Apache-2.0 MIT BSD-2-Clause ISC)
  @readme ~w(db_connection ecto ecto_sql nimble_pool postgrex)
  @notice ~w(dayoff idna telemetry telemetry_poller)
  @license_file ~r/^(license|licence|copying)(\..+)?$/i

  def run(release, output) do
    [erts, version] =
      release |> Path.join("releases/start_erl.data") |> File.read!() |> String.split()

    manifest = Path.join(release, "releases/#{version}/geared.rel")
    {:ok, [{:release, {~c"geared", vsn}, {:erts, runtime}, apps}]} = :file.consult(manifest)
    expected = Enum.map(apps, fn {name, v, _} -> "#{name}-#{v}" end)
    lib = Path.join(release, "lib")

    unless to_string(vsn) == version and to_string(runtime) == erts and
             File.regular?(Path.join(release, "erts-#{erts}/bin/beam.smp")) and
             Enum.sort(File.ls!(lib)) == Enum.sort(expected) and "geared-#{version}" in expected do
      raise "The release contents do not match #{manifest}"
    end

    entries =
      for dir <- Enum.sort(expected) do
        [file] = Path.wildcard(Path.join(lib, "#{dir}/ebin/*.app"))
        {:ok, [{:application, app, props}]} = :file.consult(file)
        v = to_string(Keyword.fetch!(props, :vsn))
        unless "#{app}-#{v}" == dir, do: raise("Version mismatch in #{file}")
        {Atom.to_string(app), v}
      end

    records =
      for {name, v} <- [{"erts", erts} | entries], name != "geared" do
        {group, license, texts} = coverage(name, v)

        purl =
          if group == "hex", do: "pkg:hex/#{name}@#{v}", else: "pkg:generic/#{group}/#{name}@#{v}"

        component = %{
          "bom-ref" => purl,
          type: if(name == "erts", do: "platform", else: "library"),
          name: name,
          version: v,
          purl: purl,
          licenses: [%{expression: license}]
        }

        {component, ["\n=== #{name} #{v} (#{license}) ===\n", texts]}
      end

    {components, sections} = Enum.unzip(records)

    bom = %{
      bomFormat: "CycloneDX",
      specVersion: "1.6",
      version: 1,
      metadata: %{component: %{type: "application", name: "geared", version: version}},
      components: components
    }

    # The Elixir 1.20.5 distribution supplies the shared Apache license text.
    apache = read!(Path.join(__DIR__, "licenses/Apache-2.0.txt"))

    notices = [
      "Geared #{version} BEAM dependencies\n",
      sections,
      "\n=== Shared Apache-2.0 license text ===\n",
      apache
    ]

    # The shell leaves the glob intact when the destination does not exist yet.
    File.mkdir_p!(output)
    File.write!(Path.join(output, "beam.NOTICES.txt"), notices)
    File.write!(Path.join(output, "beam.cdx.json"), [JSON.encode_to_iodata!(bom), "\n"])
  end

  defp coverage(name, _) when name in @elixir do
    {"elixir", "Apache-2.0", "Copyright 2012 Plataformatec\nCopyright 2021 The Elixir Team\n"}
  end

  defp coverage(name, _) when name in @otp or name == "erts" do
    {"erlang", "Apache-2.0", "Erlang/OTP, Ericsson AB and contributors\n"}
  end

  defp coverage(name, version) do
    dir = Path.join("deps", name)
    path = Path.join(dir, "hex_metadata.config")
    unless File.regular?(path), do: raise("No package metadata for #{name} #{version}")
    {:ok, terms} = :file.consult(path)
    meta = Map.new(terms)

    unless meta["name"] == name and meta["app"] == name and meta["version"] == version do
      raise "Expected #{name} #{version} in #{path}"
    end

    license =
      case meta["licenses"] do
        [id] when id in @allowed -> id
        other -> raise "Review the license for #{name}: #{inspect(other)}"
      end

    files = meta |> Map.fetch!("files") |> Enum.filter(&notice_file?/1) |> Enum.sort()
    if name in @notice and "NOTICE" not in files, do: raise("Missing NOTICE for #{name}")

    fallback =
      cond do
        Enum.any?(files, &Regex.match?(@license_file, &1)) -> []
        name in @readme and license == "Apache-2.0" -> readme_license!(dir)
        true -> raise "Missing license for #{name} #{version}"
      end

    texts =
      for file <- files do
        if Path.type(file) != :relative or ".." in Path.split(file),
          do: raise("Invalid path in #{path}")

        ["\n--- #{file} ---\n", read!(Path.join(dir, file)), "\n"]
      end

    {"hex", expression(name, license, files), [fallback, texts]}
  end

  defp notice_file?(file) do
    Regex.match?(@license_file, Path.basename(file)) or
      Regex.match?(~r/^(notice|copyright)(\..+)?$/i, Path.basename(file)) or
      String.starts_with?(file, "LICENSES/")
  end

  defp expression("dayoff", "Apache-2.0", files) do
    unless "priv/data/LICENSE" in files, do: raise("Missing Dayoff data license")
    "Apache-2.0 AND ISC AND CC-BY-SA-3.0"
  end

  defp expression("idna", "MIT", _), do: "MIT AND Apache-2.0"

  defp expression(name, _, _) when name in ["dayoff", "idna"],
    do: raise("Review the bundled licenses for #{name}")

  defp expression(_, license, _), do: license

  defp readme_license!(dir) do
    path = Path.join(dir, "README.md")
    text = read!(path)

    case Regex.run(~r/^## License\R(.*?limitations under the License\.)/ms, text) do
      [_, section] ->
        unless String.contains?(section, "Copyright") and
                 String.contains?(section, "Apache License, Version 2.0"),
               do: raise("Review the license in #{path}")

        ["\n--- README.md (License) ---\n", section, "\n"]

      _ ->
        raise "Missing license section in #{path}"
    end
  end

  defp read!(file) do
    text = File.read!(file)
    if not String.valid?(text) or String.trim(text) == "", do: raise("Invalid notice: #{file}")
    text
  end
end

[release, output] = System.argv()
BeamInventory.run(release, output)
