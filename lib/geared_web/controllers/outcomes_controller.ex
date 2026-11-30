defmodule GearedWeb.OutcomesController do
  @moduledoc """
  The outcomes page merged into the delivery page. Old links to `/outcomes`
  go to `/delivery` with the same query, so the range, the filters and the
  drill of the pull request table stay. The browser keeps the fragment,
  such as `#pull-requests`.
  """

  use GearedWeb, :controller

  def show(conn, _params) do
    query = if conn.query_string == "", do: "", else: "?" <> conn.query_string
    redirect(conn, to: "/delivery" <> query)
  end
end
