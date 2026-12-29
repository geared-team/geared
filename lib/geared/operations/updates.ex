defmodule Geared.Operations.Updates do
  @moduledoc "Compare the running server with an approved version or a public release on request."

  alias Geared.Operations
  alias Geared.Operations.Local

  def current, do: to_string(Application.spec(:geared, :vsn))

  def approved, do: System.get_env("GEARED_AVAILABLE_VERSION", "") |> String.trim()

  def available do
    target =
      case approved() do
        "" -> :persistent_term.get({__MODULE__, :latest}, "")
        version -> version
      end

    case compare(current(), target) do
      %{order: :lt, tag: tag} -> tag
      _ -> nil
    end
  end

  def check do
    result =
      case approved() do
        "" ->
          release = latest()

          :persistent_term.put(
            {__MODULE__, :latest},
            if(is_map(release), do: release.tag, else: "")
          )

          release

        version ->
          compare(current(), version)
      end

    backup = Local.last_backup(Geared.Operations.Backups.directory())
    %{release: result, backup: backup, cli: Operations.cli_version()}
  end

  defp latest do
    case Req.get("https://api.github.com/repos/geared-team/geared/releases/latest",
           retry: false,
           redirect: false,
           connect_options: [timeout: 3_000],
           receive_timeout: 5_000
         ) do
      {:ok, %{status: 200, body: %{"tag_name" => "v" <> _ = tag} = release}} ->
        compare(current(), tag, release["body"])

      {:ok, %{status: 404}} ->
        :unpublished

      _ ->
        :unavailable
    end
  end

  @doc false
  def compare(current, target, notes \\ nil) do
    with {:ok, %Version{pre: [], build: nil} = version} <-
           Version.parse(String.replace_prefix(target, "v", "")),
         order when order != :unknown <- Operations.compare_versions(current, target) do
      %{tag: "v#{version}", order: order, cli: release_cli(notes)}
    else
      _ -> :invalid
    end
  end

  defp release_cli(notes) when is_binary(notes) do
    with [_, cli] <- Regex.run(~r/^CLI (\S+)\r?$/m, notes),
         {:ok, _} <- Version.parse(cli) do
      cli
    else
      _ -> nil
    end
  end

  defp release_cli(_), do: nil
end
