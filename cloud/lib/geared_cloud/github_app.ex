defmodule GearedCloud.GitHubApp do
  @moduledoc """
  Connects GitHub App installations after the caller validates the OAuth state.
  """

  @callback_url "https://app.geared.team/github/callback"
  @api "https://api.github.com"

  def configured? do
    config = config()

    Enum.all?([:client_id, :client_secret, :private_key, :slug], fn key ->
      is_binary(config[key]) and String.trim(config[key]) != ""
    end)
  end

  def install_url(state) do
    "https://github.com/apps/#{config()[:slug]}/installations/new?" <>
      URI.encode_query(state: state)
  end

  def verify_installation(code, installation_id) do
    with :ok <- check_config(),
         {:ok, id} <- parse_id(installation_id),
         {:ok, token} <- user_token(code),
         {:ok, installation} <- find(token, "/user/installations", &match?(%{"id" => ^id}, &1)),
         %{
           "suspended_at" => nil,
           "account" => %{"id" => account_id, "login" => login, "type" => type}
         }
         when is_integer(account_id) and account_id > 0 and is_binary(login) and login != "" <-
           installation,
         :ok <- authorize(token, type, account_id) do
      {:ok, login}
    else
      {:error, _} = error -> error
      _ -> {:error, :forbidden}
    end
  end

  def installation_token(installation_id) do
    with :ok <- check_config(),
         {:ok, id} <- parse_id(installation_id),
         {:ok, jwt} <- app_jwt(),
         {:ok, %{"token" => token, "expires_at" => expiry}, _}
         when is_binary(token) and token != "" and is_binary(expiry) <-
           request(@api <> "/app/installations/#{id}/access_tokens",
             method: :post,
             auth: {:bearer, jwt}
           ),
         {:ok, datetime, _} <- DateTime.from_iso8601(expiry) do
      {:ok, token, datetime}
    else
      {:error, _} = error -> error
      _ -> {:error, :invalid_response}
    end
  end

  defp config, do: Application.get_env(:geared, :github_app, [])

  defp check_config do
    if configured?(), do: :ok, else: {:error, :not_configured}
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {number, ""} -> parse_id(number)
      _ -> {:error, :invalid_installation_id}
    end
  end

  defp parse_id(_), do: {:error, :invalid_installation_id}

  defp user_token(code) when is_binary(code) and code != "" do
    config = config()

    form = [
      client_id: config[:client_id],
      client_secret: config[:client_secret],
      code: code,
      redirect_uri: @callback_url
    ]

    case request("https://github.com/login/oauth/access_token", method: :post, form: form) do
      {:ok, %{"access_token" => token}, _} when is_binary(token) and token != "" -> {:ok, token}
      {:ok, _, _} -> {:error, :invalid_code}
      {:error, _} = error -> error
    end
  end

  defp user_token(_), do: {:error, :invalid_code}

  defp authorize(token, "User", id) do
    case request(@api <> "/user", auth: {:bearer, token}) do
      {:ok, %{"id" => ^id}, _} -> :ok
      {:ok, _, _} -> {:error, :forbidden}
      {:error, _} = error -> error
    end
  end

  defp authorize(token, "Organization", id) do
    with {:ok, _} <-
           find(token, "/user/memberships/orgs", fn
             %{"organization" => %{"id" => ^id}, "role" => "admin", "state" => "active"} -> true
             _ -> false
           end) do
      :ok
    end
  end

  defp authorize(_, _, _), do: {:error, :forbidden}

  defp find(token, path, predicate, page \\ 1) do
    with {:ok, body, links} <-
           request(@api <> path, auth: {:bearer, token}, params: [per_page: 100, page: page]) do
      items =
        case body do
          %{"installations" => installations} -> installations
          memberships -> memberships
        end

      cond do
        not is_list(items) ->
          {:error, :invalid_response}

        item = Enum.find(items, predicate) ->
          {:ok, item}

        Enum.any?(links, &String.contains?(&1, ~s(rel="next"))) ->
          find(token, path, predicate, page + 1)

        true ->
          {:error, :forbidden}
      end
    end
  end

  def repositories(token, page) when is_binary(token) and is_integer(page) and page > 0 do
    with {:ok, %{"repositories" => repos, "total_count" => total}, _}
         when is_list(repos) and is_integer(total) <-
           request(@api <> "/installation/repositories",
             auth: {:bearer, token},
             params: [per_page: 20, page: page]
           ) do
      rows = for %{"id" => id, "full_name" => name} <- repos, do: %{id: id, name: name}
      {:ok, rows, total}
    else
      _ -> :error
    end
  end

  defp request(url, options) do
    defaults = [url: url, headers: [accept: "application/json"], retry: false, redirect: false]

    case Req.request(defaults ++ options) do
      {:ok, %{status: status, body: body} = response} when status in 200..299 ->
        {:ok, body, Req.Response.get_header(response, "link")}

      {:ok, %{status: status}} ->
        {:error, {:github, status}}

      {:error, _} ->
        {:error, :request_failed}
    end
  end

  defp app_jwt do
    config = config()
    now = System.system_time(:second)
    header = encode(%{alg: "RS256", typ: "JWT"})
    claims = encode(%{iss: config[:client_id], iat: now - 60, exp: now + 540})
    message = header <> "." <> claims
    [entry] = :public_key.pem_decode(config[:private_key])
    key = :public_key.pem_entry_decode(entry)
    :RSAPrivateKey = elem(key, 0)
    signature = :public_key.sign(message, :sha256, key)
    {:ok, message <> "." <> Base.url_encode64(signature, padding: false)}
  rescue
    _ -> {:error, :invalid_private_key}
  end

  defp encode(value), do: Base.url_encode64(JSON.encode!(value), padding: false)
end
