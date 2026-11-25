defmodule Geared.Outcomes.GitHub do
  @moduledoc """
  A read-only client for the GitHub REST and GraphQL APIs.

  The token comes from `GEARED_GITHUB_TOKEN`. Without it, Geared asks the
  GitHub CLI for its token (`gh auth token`). Geared never stores or logs
  the token.
  """

  @api "https://api.github.com"

  @doc "Gets one JSON resource. Returns `{:ok, body}` or `{:error, reason}`."
  def get(path, params \\ []) do
    with {:ok, req} <- client() do
      req |> Req.get(url: path, params: params) |> result()
    end
  end

  @doc "Gets every page of a list resource, at most `max` items."
  def get_all(path, params \\ [], max \\ 1000) do
    with {:ok, req} <- client() do
      page(req, path, Keyword.merge([per_page: 100, page: 1], params), max, [])
    end
  end

  @doc "Runs a GraphQL query. A response with errors is an error, also when it has data."
  def graphql(query, variables) do
    with {:ok, req} <- client() do
      case req
           |> Req.post(url: "/graphql", json: %{query: query, variables: variables})
           |> result() do
        {:ok, %{"errors" => errors}} -> {:error, {:graphql, errors}}
        {:ok, %{"data" => data}} -> {:ok, data}
        {:ok, _other} -> {:error, :no_data}
        error -> error
      end
    end
  end

  defp page(req, path, params, max, acc) do
    case req |> Req.get(url: path, params: params) |> result() do
      {:ok, items} when is_list(items) ->
        acc = acc ++ items

        if length(items) < params[:per_page] or length(acc) >= max,
          do: {:ok, Enum.take(acc, max)},
          else: page(req, path, Keyword.update!(params, :page, &(&1 + 1)), max, acc)

      {:ok, _other} ->
        {:error, :not_a_list}

      error ->
        error
    end
  end

  defp result({:ok, %Req.Response{status: 200, body: body}}), do: {:ok, body}
  defp result({:ok, %Req.Response{status: status}}), do: {:error, {:http, status}}
  defp result({:error, exception}), do: {:error, Exception.message(exception)}

  defp client do
    case token() do
      nil ->
        {:error, :no_token}

      token ->
        options = Keyword.get(config(), :req_options, [])

        {:ok,
         Req.new(
           [
             base_url: @api,
             auth: {:bearer, token},
             headers: [{"accept", "application/vnd.github+json"}],
             receive_timeout: 30_000
           ] ++ options
         )}
    end
  end

  defp token do
    config()[:token] || gh_token()
  end

  defp gh_token do
    with path when is_binary(path) <- System.find_executable("gh"),
         {out, 0} <- System.cmd(path, ["auth", "token"], stderr_to_stdout: false) do
      case String.trim(out) do
        "" -> nil
        token -> token
      end
    else
      _ -> nil
    end
  end

  defp config, do: Application.get_env(:geared, :github, [])
end
