defmodule GearedWeb.AnalyticsController do
  use GearedWeb, :controller

  alias Geared.Analytics

  def totals(conn, params) do
    conn = put_resp_header(conn, "cache-control", "no-store")

    with {:ok, token} <- credential(),
         ["Bearer " <> supplied] <- get_req_header(conn, "authorization"),
         true <- Plug.Crypto.secure_compare(token, supplied) do
      report(conn, params)
    else
      :disabled ->
        conn |> put_status(404) |> json(%{error: "not_found"})

      _ ->
        conn
        |> put_resp_header("www-authenticate", "Bearer")
        |> put_status(401)
        |> json(%{error: "unauthorized"})
    end
  end

  defp credential do
    token = System.get_env("GEARED_ANALYTICS_TOKEN")

    if is_binary(token) and Regex.match?(~r/\A[A-Za-z0-9_-]{32,}\z/, token) and
         not String.starts_with?(token, ["gt_", "gto_"]) and
         token != Application.get_env(:geared, :metrics_token) do
      {:ok, token}
    else
      :disabled
    end
  end

  defp report(conn, params) do
    with %{"from" => from, "to" => to}
         when map_size(params) == 2 and is_binary(from) and is_binary(to) <- params,
         {:ok, first} when first.year > 0 <- Date.from_iso8601(from),
         {:ok, last} <- Date.from_iso8601(to),
         true <- Date.diff(last, first) in 1..366 do
      filters = %{
        since: DateTime.new!(first, ~T[00:00:00]),
        until: DateTime.new!(last, ~T[00:00:00]),
        teams: :all,
        agent: nil
      }

      human = Analytics.Timing.human_seconds(filters)
      summary = Analytics.overview(filters, human).total
      agent_hours = Analytics.supervision(filters, human) |> Enum.sum_by(& &1.agent_hours)
      usage = Analytics.headline(filters)

      json(conn, %{
        from: first,
        to: last,
        totals: %{
          deliveries: summary.deliveries,
          human_hours: summary.human_hours,
          agent_hours: agent_hours,
          spend_usd: summary.spend,
          sessions: usage.sessions,
          tokens: usage.tokens,
          commits: usage.commits
        }
      })
    else
      _ -> conn |> put_status(400) |> json(%{error: "invalid_period"})
    end
  end
end
