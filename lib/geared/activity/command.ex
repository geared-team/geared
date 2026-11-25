defmodule Geared.Activity.Command do
  @moduledoc """
  Reduces a shell command to its first word, and the second word when it is
  a subcommand, for example `git status`. Paths, flags and arguments are not
  kept, so the prefix holds no file names or secrets. OpenTelemetry and
  transcripts both use this rule.
  """

  @doc "The prefix of the command in a JSON object of tool parameters, or nil."
  def from_json(json) do
    with json when is_binary(json) <- json,
         {:ok, %{} = params} <- Jason.decode(json),
         cmd when is_binary(cmd) <- params["cmd"] || params["command"] || params["full_command"] do
      prefix(cmd)
    else
      _ -> nil
    end
  end

  # Tools whose second word names a subcommand, as in `git status`. For any
  # other tool the second word can be a file name or a secret, so Geared drops it.
  @subcommand_tools ~w(git gh npm pnpm yarn bun npx mix cargo go docker podman kubectl helm
                       uv pip pipx poetry bundle rails make brew terraform aws gcloud dotnet deno)

  @doc "The prefix of one shell command, or nil."
  def prefix(cmd) do
    # Command substitutions run another command and can name secret files,
    # so they are removed first. OptionParser.split follows shell quotes and
    # backslashes, so a quoted value stays one word. Leading `NAME=value` words
    # set environment variables and can hold secrets. Subshell and group
    # brackets are not part of the command.
    words =
      cmd
      |> String.replace(~r/\$\([^)]*\)|`[^`]*`/, "")
      |> OptionParser.split()
      |> Enum.map(&String.replace(&1, ~r/^[({]+|[)};]+$/, ""))
      |> Enum.drop_while(&(&1 == "" or &1 =~ ~r/^[A-Za-z_][A-Za-z0-9_]*=/))

    case words do
      [first | rest] -> command_name(Path.basename(first), List.first(rest))
      [] -> nil
    end
  end

  # A subcommand is a lowercase word. Only Mix task names have dots, as in
  # `mix phx.server`. For other tools a dotted word is usually a file name.
  defp subcommand?(_tool, nil), do: false
  defp subcommand?("mix", word), do: word =~ ~r/^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_.]*)*$/
  defp subcommand?(_tool, word), do: word =~ ~r/^[a-z][a-z0-9-]*$/

  # Geared stores a word only when it has the shape of a command name.
  defp command_name(tool, second) do
    cond do
      not (tool =~ ~r/^[A-Za-z0-9_.+-]+$/) ->
        nil

      tool in @subcommand_tools and subcommand?(tool, second) ->
        "#{tool} #{second}"

      true ->
        tool
    end
  end
end
