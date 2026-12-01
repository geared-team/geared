defmodule GearedWeb.PracticesController do
  @moduledoc """
  The drivers and configurations pages merged into the practices page.
  Old links to `/drivers` and `/configs` go to `/practices` with the same
  query, so the range and the filters stay.
  """

  use GearedWeb, :controller

  def show(%{query_string: ""} = conn, _params), do: redirect(conn, to: "/practices")
  def show(conn, _params), do: redirect(conn, to: "/practices?" <> conn.query_string)
end
