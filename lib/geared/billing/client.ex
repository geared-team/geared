defmodule Geared.Billing.Client do
  @moduledoc "Reads Claude Code costs and ChatGPT workspace usage for complete UTC days."

  def valid_workspace?(id), do: is_binary(id) and Regex.match?(~r/\A[A-Za-z0-9_-]{1,160}\z/, id)

  def valid_key?(:chatgpt, "sk-ant-" <> _), do: false
  def valid_key?(:claude, "sk-admin-" <> _), do: false
  def valid_key?(_, "sk-proj-" <> _), do: false

  def valid_key?(_, key),
    do: is_binary(key) and byte_size(key) <= 1024 and Regex.match?(~r/\A[!-~]+\z/, key)

  @doc """
  Fetches both dates and all days between them in UTC. Missing days have no rows.
  A failed page invalidates the whole result. Tests can supply a local Req plug.
  """
  def fetch(provider, credentials, first_date, last_date, opts \\ []) do
    {key, workspace} =
      case credentials do
        %{"token" => key, "workspace_id" => id} -> {key, id}
        key -> {key, nil}
      end

    cond do
      provider not in [:chatgpt, :claude] ->
        {:error, :unsupported_provider}

      is_nil(key) or (is_binary(key) and String.trim(key) == "") ->
        {:error, :missing_key}

      not valid_key?(provider, key) ->
        {:error, :invalid_key}

      not is_struct(first_date, Date) or not is_struct(last_date, Date) or
        Date.compare(first_date, last_date) == :gt or last_date == ~D[9999-12-31] ->
        {:error, :invalid_range}

      provider == :chatgpt and not valid_workspace?(workspace) ->
        {:error, :invalid_workspace}

      true ->
        plug = Keyword.get(opts, :plug, Application.get_env(:geared, __MODULE__, [])[:plug])
        windows(provider, {key, workspace}, first_date, last_date, plug, [])
    end
  end

  defp windows(provider, key, first, last, plug, rows) do
    days = if provider == :claude, do: 31, else: 180
    stop = Date.add(first, min(days, Date.diff(last, first) + 1))
    dates = Date.range(first, Date.add(stop, -1))
    request = request(provider, key, first, stop, plug)

    with {:ok, rows} <- pages(request, provider, dates, MapSet.new(), rows) do
      if Date.after?(stop, last) do
        {:ok, Enum.reverse(rows)}
      else
        windows(provider, key, stop, last, plug, rows)
      end
    end
  end

  defp request(:chatgpt, {key, id}, first, stop, plug) do
    build(
      "https://api.chatgpt.com/v1/analytics/workspaces/#{id}/usage",
      [{"authorization", "Bearer " <> key}],
      [
        start_time: DateTime.to_unix(midnight(first)),
        end_time: DateTime.to_unix(midnight(stop)),
        limit: 1000
      ],
      plug
    )
  end

  defp request(:claude, {key, _}, first, stop, plug) do
    build(
      "https://api.anthropic.com/v1/organizations/analytics/cost",
      [
        {"x-api-key", key},
        {"anthropic-version", "2026-10-21"},
        {"anthropic-beta", "analytics-usage-cost-2026-08-24"}
      ],
      [
        starting_at: DateTime.to_iso8601(midnight(first)),
        ending_at: DateTime.to_iso8601(midnight(stop)),
        time_bucket_width: "1d",
        "products[]": "claude_code",
        "group_by[]": "cost_type",
        order_by: "time",
        order: "asc",
        limit: 1000
      ],
      plug
    )
  end

  defp midnight(date), do: DateTime.new!(date, ~T[00:00:00])

  defp build(url, headers, params, plug) do
    Req.new(
      url: url,
      headers: headers,
      params: params,
      redirect: false,
      retry: false,
      receive_timeout: 15_000,
      decode_body: false,
      plug: plug
    )
  end

  defp pages(request, provider, dates, seen, rows) do
    with {:ok, page} <- get(request),
         {:ok, rows} <- parse(provider, page["data"], dates, rows) do
      case page do
        %{"has_more" => false} ->
          {:ok, rows}

        %{"has_more" => true, "next_page" => cursor} when is_binary(cursor) and cursor != "" ->
          if MapSet.member?(seen, cursor) or MapSet.size(seen) >= 1_000 do
            {:error, :invalid_response}
          else
            next = Req.merge(request, params: [page: cursor])
            pages(next, provider, dates, MapSet.put(seen, cursor), rows)
          end

        _ ->
          {:error, :invalid_response}
      end
    end
  end

  defp get(request) do
    case Req.get(request) do
      {:ok, %{status: 200, body: body}} ->
        case JSON.decode(body, nil, float: &Decimal.new/1) do
          {%{"data" => data} = page, nil, ""} when is_list(data) -> {:ok, page}
          _ -> {:error, :invalid_response}
        end

      {:ok, %{status: status}} when status in [401, 403] ->
        {:error, :unauthorized}

      {:ok, %{status: 429}} ->
        {:error, :rate_limited}

      _ ->
        {:error, :request_failed}
    end
  end

  defp parse(provider, data, dates, rows) do
    Enum.reduce_while(data, {:ok, rows}, fn item, {:ok, rows} ->
      case add(provider, item, dates, rows) do
        {:ok, rows} -> {:cont, {:ok, rows}}
        _ -> {:halt, {:error, :invalid_response}}
      end
    end)
  end

  defp add(
         :chatgpt,
         %{
           "object" => "workspace.usage.result",
           "start_time" => start,
           "end_time" => stop,
           "totals" => totals
         },
         dates,
         rows
       )
       when is_integer(start) and stop == start + 86400 and is_map(totals) do
    with {:ok, time} <- DateTime.from_unix(start),
         date = DateTime.to_date(time),
         true <- date in dates and time == midnight(date),
         {unit, value} <- usage(totals["cost_usd"], totals["credits"]),
         {:ok, amount} <- decimal(value) do
      {:ok, [%{date: date, amount: amount, category: "Workspace usage", unit: unit} | rows]}
    end
  end

  defp add(
         :claude,
         %{
           "starting_at" => start,
           "group" => group,
           "cost" => %{"amount" => amount, "currency" => "USD"}
         },
         dates,
         rows
       )
       when is_binary(start) and is_map(group) and is_binary(amount) do
    with {:ok, time, _} <- DateTime.from_iso8601(start),
         date = DateTime.to_date(time),
         true <- date in dates and DateTime.compare(time, midnight(date)) == :eq,
         {:ok, cents} <- decimal(amount) do
      row(date, %{cents | exp: cents.exp - 2}, group["cost_type"], rows)
    end
  end

  defp add(_, _, _, _), do: :invalid

  defp usage(usd, nil), do: {:usd, usd}
  defp usage(nil, credits), do: {:credits, credits}
  defp usage(_, _), do: :invalid

  defp decimal(value) when is_integer(value) or is_struct(value, Decimal),
    do: {:ok, Decimal.new(value)}

  defp decimal(value) when is_binary(value) do
    case Decimal.parse(value) do
      {%Decimal{coef: coef} = amount, ""} when is_integer(coef) -> {:ok, amount}
      _ -> :invalid
    end
  end

  defp decimal(_), do: :invalid

  defp row(date, amount, category, rows) when is_nil(category) or is_binary(category) do
    {:ok, [%{date: date, amount: amount, category: category || "Other", unit: :usd} | rows]}
  end

  defp row(_, _, _, _), do: :invalid
end
