defmodule GearedWeb.ExportController do
  @moduledoc """
  The CSV export of the tables (`GearedWeb.Table`). A table gets all rows
  of the same query as its page, without pages: the same access rules
  (`Geared.Accounts.analytics_filters/3`), range, filters and sort. The
  `export/3` function of the page gives the rows. `cost-lines` is the
  long file of the Token cost page, one row for each day, person, team, agent,
  model, repository and token type (`Geared.Analytics.CostLines`).

  The file goes out in parts of 1,000 lines, so a large file does not
  wait for its last line. `GearedWeb.Table.csv/2` rounds every number.
  """

  use GearedWeb, :controller

  alias GearedWeb.{DateRange, Table}

  @part 1000

  # The page, its access level and its default range.
  @tables %{
    "sessions" => {GearedWeb.SessionsLive, :person, "30d"},
    "outcomes" => {GearedWeb.WasteLive, :person, "30d"},
    "waste" => {GearedWeb.WasteLive, :person, "30d"},
    "pull-requests" => {GearedWeb.DeliveryLive, :team, "30d"},
    "people" => {GearedWeb.PeopleLive, :person, "30d"},
    "toolset" => {GearedWeb.ToolsetLive, :team, "30d"},
    "permissions" => {GearedWeb.PermissionsLive, :team, "30d"},
    "spend" => {GearedWeb.DashboardLive, :team, "30d"},
    "cost-lines" => {GearedWeb.DashboardLive, :team, "30d"},
    "supervision" => {GearedWeb.AttentionLive, :team, "30d"},
    "tool-failures" => {GearedWeb.ToolFailuresLive, :person, "30d"},
    "practices" => {GearedWeb.PracticesLive, :team, "90d"}
  }

  @doc "The names of the tables that export."
  def tables, do: Map.keys(@tables)

  def show(conn, params) do
    case {get_session(conn, :demo), params["sample"], conn.assigns.current_scope} do
      {true, "1", %{user: %{role: "admin"}}} ->
        Geared.Tenant.run(:demo, fn ->
          export(assign(conn, :current_scope, Geared.Accounts.Scope.demo()), params)
        end)

      {nil, nil, _} ->
        export(conn, params)

      _ ->
        send_resp(conn, :forbidden, "Reload the report before you export it.")
    end
  end

  defp export(conn, %{"table" => name} = params) do
    with {:ok, {page, level, default}} <- Map.fetch(@tables, name),
         {:access, {:ok, access}} <-
           {:access, Geared.Accounts.analytics_filters(conn.assigns.current_scope, params, level)},
         range = DateRange.parse(params, default),
         {:access, {:ok, file, columns, rows}} <- {:access, page.export(range, access, params)},
         {:access, {:ok, _}} <-
           {:access, Geared.Accounts.record_export(conn.assigns.current_scope, name)} do
      conn =
        conn
        |> put_resp_content_type("text/csv")
        |> put_resp_header(
          "content-disposition",
          ~s(attachment; filename="#{file}-#{range.from}-#{range.to}.csv")
        )
        |> send_chunked(200)

      columns
      |> Table.csv(rows)
      |> Stream.chunk_every(@part)
      |> Enum.reduce_while(conn, fn lines, conn ->
        case chunk(conn, lines) do
          {:ok, conn} -> {:cont, conn}
          {:error, :closed} -> {:halt, conn}
        end
      end)
    else
      :error -> send_resp(conn, 404, "No such table.")
      {:access, _} -> send_resp(conn, 403, "You do not have access to this data.")
    end
  end
end
