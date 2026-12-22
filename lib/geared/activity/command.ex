defmodule Geared.Activity.Command do
  @moduledoc """
  Rules for shell commands that every source uses: transcripts, agent hooks
  and OpenTelemetry.

  - A command prefix is the first word of a command, and the second word
    when it is a subcommand, for example `git status`. Paths, flags and
    arguments are not kept, so the prefix holds no file names or secrets.
  - From the output of a command, Geared keeps only the pull request URL of
    `gh pr create` and the commit SHA of `git commit`.
  """

  @doc "The prefix of the command in a JSON object of tool parameters, or nil."
  def from_json(json) do
    with json when is_binary(json) <- json,
         {:ok, %{} = params} <- JSON.decode(json),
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
      |> split_words()
      |> Enum.map(&String.replace(&1, ~r/^[({]+|[)};]+$/, ""))
      |> Enum.drop_while(&(&1 == "" or &1 =~ ~r/^[A-Za-z_][A-Za-z0-9_]*=/))

    case words do
      [first | rest] -> command_name(Path.basename(first), List.first(rest))
      [] -> nil
    end
  end

  defp split_words(cmd) do
    OptionParser.split(cmd)
  rescue
    # A truncated command can end inside a quote. Omit its prefix.
    RuntimeError -> []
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

  @doc "Whether a shell command creates a pull request."
  def pr_create?(cmd), do: is_binary(cmd) and cmd =~ ~r/\bgh\s+pr\s+create\b/

  @pr_url ~r{https://github\.com/([\w.-]+)/([\w.-]+)/pull/(\d+)}

  @doc """
  The pull request links in the output of a `gh pr create` call. Geared
  keeps only the URL, the repository and the number from that output.
  """
  def pr_links(text) do
    @pr_url
    |> Regex.scan(text)
    |> Enum.map(fn [url, owner, name, number] ->
      %{"url" => url, "repo" => "#{owner}/#{name}", "number" => String.to_integer(number)}
    end)
    |> Enum.uniq()
  end

  @doc "Whether a shell command makes a git commit."
  def commit?(cmd), do: is_binary(cmd) and cmd =~ ~r/\bgit\s+(-C\s+\S+\s+)?commit\b/

  @commit_line ~r/^\[[^\]\n]*?\b([0-9a-f]{7,40})\]/m

  @doc """
  The short SHA in the output of `git commit`, for example `abc1234` in
  `[main abc1234] Fix the parser`, or nil.
  """
  def commit_sha(output) when is_binary(output) do
    case Regex.run(@commit_line, output) do
      [_, sha] -> sha
      nil -> nil
    end
  end

  def commit_sha(_output), do: nil
end
