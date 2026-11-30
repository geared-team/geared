defmodule GearedWeb.RedirectController do
  @moduledoc """
  A page that moved to a new path. Old links go to the new path with the
  same query, so the range, the team and the sort stay. The route gives the
  new path in its `to` assign.
  """

  use GearedWeb, :controller

  def show(%{assigns: %{to: to}, query_string: ""} = conn, _params), do: redirect(conn, to: to)

  def show(%{assigns: %{to: to}} = conn, _params),
    do: redirect(conn, to: to <> "?" <> conn.query_string)
end
