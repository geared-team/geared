defmodule Geared.Ingest.Hook do
  @moduledoc """
  Reads the JSON that a Claude Code or Codex PostToolUse hook sends after a
  shell command.

  Geared keeps two facts and drops the rest of the JSON, the command output
  included:

  - The pull request URL in the output of `gh pr create`.
  - The commit SHA and the repository after `git commit`.

  The hook command adds headers that the JSON does not have:

  - `x-geared-agent`: `claude_code` or `codex`.
  - `x-geared-repo`: the `origin` remote of the repository.
  - `x-geared-head`: the SHA of `HEAD` after the command.
  - `x-geared-resource`: the value of `OTEL_RESOURCE_ATTRIBUTES`, so the
    rows get the same team as the OpenTelemetry data.
  """

  alias Geared.Activity.Command

  @agents ~w(claude_code codex)

  @doc "The activity rows for one hook call. `headers` is a map with lowercase names."
  def rows(%{"session_id" => session} = body, headers) when is_binary(session) do
    command = command(body["tool_input"])
    output = output(body["tool_response"])
    agent = if headers["x-geared-agent"] in @agents, do: headers["x-geared-agent"]
    call = body["tool_use_id"] || body["call_id"] || session

    base = %{
      agent: agent,
      session_id: session,
      time: DateTime.utc_now(),
      attributes: resource(headers["x-geared-resource"])
    }

    pr_rows(base, call, command, output) ++ commit_rows(base, command, output, headers)
  end

  def rows(_body, _headers), do: []

  defp pr_rows(base, call, command, output) do
    if Command.pr_create?(command) do
      for link <- Command.pr_links(output) do
        row(base, "pull_request", "#{base.agent}:pr:#{call}:#{link["url"]}", link)
      end
    else
      []
    end
  end

  # The output has the short SHA. HEAD after the command has the full SHA,
  # when it starts with the short one.
  defp commit_rows(base, command, output, headers) do
    with true <- Command.commit?(command),
         short when is_binary(short) <- Command.commit_sha(output),
         repo when is_binary(repo) <- github_repo(headers["x-geared-repo"]) do
      head = headers["x-geared-head"] || ""
      sha = if String.starts_with?(head, short), do: head, else: short

      [
        row(base, "commit", "commit:#{repo}:#{sha}:#{base.session_id}", %{
          "sha" => sha,
          "repo" => repo
        })
      ]
    else
      _ -> []
    end
  end

  defp row(base, kind, key, data) do
    Map.merge(base, %{
      source: "hook",
      source_key: key,
      name: "hook.#{kind}",
      kind: kind,
      data: data
    })
  end

  defp command(%{"command" => cmd}) when is_binary(cmd), do: cmd
  defp command(%{"command" => cmd}) when is_list(cmd), do: Enum.join(cmd, " ")
  defp command(%{"cmd" => cmd}), do: command(%{"command" => cmd})
  defp command(_input), do: nil

  # The shape of the tool response is different for each agent and tool, so
  # Geared reads every text value in it.
  defp output(text) when is_binary(text), do: text
  defp output(map) when is_map(map), do: map |> Map.values() |> Enum.map_join("\n", &output/1)
  defp output(list) when is_list(list), do: Enum.map_join(list, "\n", &output/1)
  defp output(_value), do: ""

  @doc """
  The `owner/name` of a GitHub remote URL, or nil for another host.

      iex> Geared.Ingest.Hook.github_repo("git@github.com:acme/api.git")
      "acme/api"
  """
  def github_repo(url) when is_binary(url) do
    case Regex.run(~r{github\.com[:/]+([\w.-]+)/([\w.-]+?)(?:\.git)?/?$}, String.trim(url)) do
      [_, owner, name] -> "#{owner}/#{name}"
      nil -> nil
    end
  end

  def github_repo(_url), do: nil

  # OTEL_RESOURCE_ATTRIBUTES is a list of key=value pairs with percent
  # encoding, separated by commas.
  defp resource(value) when is_binary(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.flat_map(fn pair ->
      case String.split(pair, "=", parts: 2) do
        [k, v] when k != "" -> [{URI.decode(String.trim(k)), URI.decode(String.trim(v))}]
        _ -> []
      end
    end)
    |> Map.new()
  end

  defp resource(_value), do: %{}
end
