defmodule Geared.OIDC.HTTP do
  @moduledoc "Send Oidcc requests through Req without forwarding credentials across redirects."
  @behaviour :oidcc_http_adapter

  def https?(url) do
    is_binary(url) and
      match?(
        {:ok, %URI{scheme: "https", host: host, userinfo: nil, fragment: nil}}
        when host not in [nil, ""],
        URI.new(url)
      )
  end

  @impl true
  def request(method, request, options, _, _) do
    {url, headers, body} =
      case request do
        {url, headers} -> {url, headers, nil}
        {url, headers, type, body} -> {url, [{"content-type", type} | headers], body}
      end

    url = IO.iodata_to_binary(url)
    timeout = Keyword.fetch!(options, :timeout)

    with true <- https?(url),
         {:ok, response} <-
           Req.request(
             method: method,
             url: url,
             headers: for({k, v} <- headers, do: {to_string(k), IO.iodata_to_binary(v)}),
             body: body,
             redirect: false,
             retry: false,
             raw: true,
             connect_options: [timeout: timeout],
             receive_timeout: timeout,
             into: &collect/2
           ),
         body when is_binary(body) <- response.body do
      headers =
        for {name, values} <- response.headers,
            value <- values,
            do: {String.to_charlist(name), :binary.bin_to_list(value)}

      {:ok, {{~c"HTTP/1.1", response.status, ~c""}, headers, body}}
    else
      _ -> {:error, :provider_request_failed}
    end
  end

  defp collect({:data, data}, {req, resp}) do
    if byte_size(resp.body) + byte_size(data) <= 1_048_576 do
      {:cont, {req, %{resp | body: resp.body <> data}}}
    else
      {:halt, {req, %{resp | body: :too_large}}}
    end
  end
end
