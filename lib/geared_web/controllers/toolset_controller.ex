defmodule GearedWeb.ToolsetController do
  @moduledoc """
  The MCP and skills pages merged into the toolset page
  (`GearedWeb.ToolsetLive`). Old links to `/mcp` and `/skills` go to
  `/toolset` with the same query and the matching kind.
  """

  use GearedWeb, :controller

  def mcp(conn, _params), do: to_toolset(conn, "mcp")
  def skills(conn, _params), do: to_toolset(conn, "skill")

  defp to_toolset(conn, kind) do
    query =
      conn.query_string
      |> String.split("&", trim: true)
      |> Enum.reject(&String.starts_with?(&1, "kind="))

    redirect(conn, to: "/toolset?" <> Enum.join(["kind=#{kind}" | query], "&"))
  end
end
