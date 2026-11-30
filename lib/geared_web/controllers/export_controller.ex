defmodule GearedWeb.ExportController do
  @moduledoc """
  The CSV export of the tables (`GearedWeb.Table`). A table gets all rows
  of the same query as its page, without pages: the same access rules
  (`Geared.Accounts.analytics_filters/3`), range, filters and sort. The
  `export/3` function of the page gives the rows.
  """

  use GearedWeb, :controller

  alias GearedWeb.{DateRange, Table}

  # The page, its access level and its default range.
  @tables %{
    "sessions" => {GearedWeb.SessionsLive, :person, "30d"},
    "waste" => {GearedWeb.WasteLive, :person, "30d"},
    "pull-requests" => {GearedWeb.OutcomesLive, :team, "30d"},
    "people" => {GearedWeb.PeopleLive, :person, "30d"},
    "permissions" => {GearedWeb.PermissionsLive, :team, "30d"},
    "spend-by-person" => {GearedWeb.DashboardLive, :team, "30d"},
    "supervision" => {GearedWeb.AttentionLive, :team, "30d"},
    "mcp-servers" => {GearedWeb.McpLive, :team, "30d"},
    "mcp-tools" => {GearedWeb.McpLive, :team, "30d"},
    "tool-failures" => {GearedWeb.ToolFailuresLive, :person, "30d"},
    "configs" => {GearedWeb.ConfigsLive, :team, "30d"},
    "config-groups" => {GearedWeb.ConfigsLive, :team, "30d"}
  }

  def show(conn, %{"table" => name} = params) do
    with {:ok, {page, level, default}} <- Map.fetch(@tables, name),
         {:access, {:ok, access}} <-
           {:access, Geared.Accounts.analytics_filters(conn.assigns.current_scope, params, level)},
         range = DateRange.parse(params, default),
         {:access, {:ok, file, columns, rows}} <- {:access, page.export(range, access, params)} do
      conn
      |> put_resp_content_type("text/csv")
      |> put_resp_header(
        "content-disposition",
        ~s(attachment; filename="#{file}-#{range.from}-#{range.to}.csv")
      )
      |> send_resp(200, Table.csv(columns, rows))
    else
      :error -> send_resp(conn, 404, "No such table.")
      {:access, _} -> send_resp(conn, 403, "You do not have access to this data.")
    end
  end
end
