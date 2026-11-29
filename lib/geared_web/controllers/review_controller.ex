defmodule GearedWeb.ReviewController do
  @moduledoc """
  The review page merged into the home page. Old links to `/review` go to
  `/` with the same query, so the team, the range and the 3 months view
  (`view=month`) stay. A review was weekly, so a link without a range
  opens the last 7 days.
  """

  use GearedWeb, :controller

  def show(conn, params) do
    range = if Enum.any?(~w(range from to), &Map.has_key?(params, &1)), do: [], else: ["range=7d"]
    query = Enum.reject([conn.query_string | range], &(&1 == ""))

    redirect(conn, to: "/?" <> Enum.join(query, "&"))
  end
end
