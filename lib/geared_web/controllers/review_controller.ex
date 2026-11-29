defmodule GearedWeb.ReviewController do
  @moduledoc """
  The review page merged into the home page. Old links to `/review` go to
  `/` with the same query, so the team, the range and the 3 months view
  (`view=month`) stay. A review was weekly, so a link without a range
  opens the last 7 days.
  """

  use GearedWeb, :controller

  def show(conn, params) do
    query =
      if Enum.any?(~w(range from to), &Map.has_key?(params, &1)),
        do: params,
        else: Map.put(params, "range", "7d")

    redirect(conn, to: "/?" <> URI.encode_query(query))
  end
end
