defmodule GearedWeb.McpLive do
  @moduledoc """
  The MCP servers and tools that the agents call (`Geared.Analytics.Mcp`):
  one table of servers and one `GearedWeb.Table` of tools, with calls,
  failures, sessions, people, result tokens and the trend of the range.
  Each count links to the sessions or the failures behind it.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Activity
  alias Geared.Analytics.Mcp
  alias GearedWeb.{Metrics, PeopleViz, Table}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @doc "The columns of the tool table and of its CSV export. The server table has the first two less."
  def columns(kind \\ :tools) do
    names =
      if kind == :tools,
        do: [
          %{key: "tool", label: "Tool", numeric: false, csv: & &1.tool},
          %{key: "server", label: "Server", numeric: false, csv: & &1.server}
        ],
        else: [
          %{key: "server", label: "Server", numeric: false, csv: & &1.server},
          %{key: "tools", label: "Tools", numeric: true, csv: & &1.tools}
        ]

    names ++
      [
        %{key: "calls", label: Metrics.name(:tool_calls), numeric: true, csv: & &1.calls},
        %{key: "failures", label: "Failures", numeric: true, csv: & &1.failures},
        %{
          key: "rate",
          label: Metrics.name(:tool_failure_rate),
          numeric: true,
          csv: &rate/1,
          sort: &rate/1
        },
        %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
        %{key: "people", label: "People", numeric: true, csv: & &1.people},
        %{key: "tokens", label: "Result tokens", numeric: true, csv: & &1.tokens},
        %{key: "cost", label: "#{Metrics.name(:result_cost)}, USD", numeric: true, csv: & &1.cost}
      ]
  end

  @doc "All rows of the server or the tool table for `params`, for the CSV export."
  def export(range, access, params) do
    page = Mcp.page(DateRange.filters(range, access))

    case params["table"] do
      "mcp-servers" ->
        {:ok, "mcp-servers", columns(:servers), page.servers}

      _ ->
        t = table(params)
        {:ok, "mcp-tools", columns(), Table.sort(page.tools, t, columns())}
    end
  end

  defp table(params), do: Table.params(params, columns(), {"calls", "desc"})

  defp rate(%{calls: 0}), do: nil
  defp rate(row), do: row.failures / row.calls

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load(&1, params))
  end

  @impl true
  def handle_info({:ingested, _}, socket),
    do: {:noreply, load(socket, socket.assigns.range.query)}

  defp load(socket, params) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
    page = Mcp.page(filters)
    t = table(params)
    {rows, t} = page.tools |> Table.sort(t, columns()) |> Table.slice(t)

    assign(socket,
      page: page,
      rows: rows,
      table: t,
      columns: columns(),
      gap: if(page.servers == [], do: Geared.Analytics.Health.gap(filters, :tool_details))
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="MCP">
        Which MCP servers do the agents use?
        <:subtitle>
          The agents report each call of an MCP tool, with its result. This page shows the calls, the failures, the sessions and the people of each server and tool, and what the results add to the context.
        </:subtitle>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <p :if={@page.unnamed.calls > 0} id="mcp-unnamed" class="text-xs text-muted-foreground">
        {count(@page.unnamed.calls, "MCP call")} in {count(@page.unnamed.sessions, "session")} {if @page.unnamed.calls ==
                                                                                                     1,
                                                                                                   do:
                                                                                                     "has",
                                                                                                   else:
                                                                                                     "have"} no server name. Claude Code sends the names only with OTEL_LOG_TOOL_DETAILS=1.
        <.link id="mcp-health" navigate={~p"/health"} class="underline hover:text-foreground">
          Health shows who does not send the tool details.
        </.link>
      </p>

      <.card id="mcp-servers" title="Servers">
        <div :if={@page.servers != []} class="mb-3">
          <Table.tools
            for="mcp-servers-table"
            export="mcp-servers"
            range={@range}
            total={length(@page.servers)}
          />
        </div>
        <.rows_table
          :if={@page.servers != []}
          id="mcp-servers-table"
          kind={:servers}
          rows={@page.servers}
          range={@range}
          access={@access}
          bucket={@page.bucket}
        />
        <.empty :if={@page.servers == []}>No MCP call with a server name in this period.</.empty>
        <GearedWeb.HealthLive.gap id="mcp-gap" signal={:tool_details} gap={@gap} />
      </.card>

      <.card id="mcp-tools" title={"#{Table.count(@table.total)} MCP tools"}>
        <div :if={@rows != []} class="mb-3">
          <Table.tools for="mcp-tools-table" export="mcp-tools" range={@range} total={@table.total} />
        </div>
        <.rows_table
          :if={@rows != []}
          id="mcp-tools-table"
          kind={:tools}
          rows={@rows}
          range={@range}
          access={@access}
          bucket={@page.bucket}
          table={@table}
          columns={@columns}
        />
        <Table.pager :if={@rows != []} id="mcp-tools-pager" table={@table} range={@range} />
        <.empty :if={@rows == []}>No MCP call with a tool name in this period.</.empty>
      </.card>

      <p class="text-xs text-muted-foreground">
        {Metrics.label(:tool_failure_rate)}. A rate from fewer than {Metrics.low_confidence_events()} calls has the low confidence label. Result tokens: the size of the results that Claude Code sends, with {Geared.Analytics.Context.bytes_per_token()} bytes for each token. {Metrics.label(
          :result_cost
        )}. "Not collected": no call of the tool sent a result size. The trend shows the calls of each {bucket(
          @page.bucket
        )} of the range, oldest first.
      </p>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :kind, :atom, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :bucket, :integer, required: true
  attr :table, Table, default: nil
  attr :columns, :list, default: nil

  defp rows_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} class="w-full min-w-[860px] text-sm">
        <thead>
          <tr>
            <%= if @table do %>
              <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
            <% else %>
              <.th :for={c <- columns(@kind)} numeric={c.numeric}>{c.label}</.th>
            <% end %>
            <.th>Trend</.th>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @rows}
            id={"#{@id}-#{dom(row)}"}
            class="border-t border-border transition-colors hover:bg-muted"
          >
            <%= if @kind == :tools do %>
              <td class="py-2.5 pr-4 font-medium">{row.tool}</td>
              <td class="py-2.5 pr-4 text-muted-foreground">{row.server}</td>
            <% else %>
              <td class="py-2.5 pr-4 font-medium">{row.server}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{row.tools}</td>
            <% end %>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                id={"#{@id}-#{dom(row)}-calls"}
                navigate={Filters.path(@range, @access, "/sessions", dim(row))}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.calls)}
              </.link>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                :if={row.failures > 0}
                id={"#{@id}-#{dom(row)}-failures"}
                navigate={Filters.path(@range, @access, "/tool-failures", dim(row))}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.failures)}
              </.link>
              <span :if={row.failures == 0}>0</span>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {Metrics.format(:tool_failure_rate, rate(row))}
              <.low_confidence
                :if={Metrics.low_confidence?(row.calls)}
                id={"#{@id}-#{dom(row)}-low-confidence"}
                class="block"
                n={row.calls}
                unit="calls"
              />
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.sessions)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.people)}</td>
            <td class={["py-2.5 pr-4 text-right tabular-nums", !row.tokens && "text-muted-foreground"]}>
              {if row.tokens, do: compact(row.tokens), else: "Not collected"}
            </td>
            <td class={["py-2.5 pr-4 text-right tabular-nums", !row.cost && "text-muted-foreground"]}>
              <%= cond do %>
                <% row.cost -> %>
                  {usd_short(row.cost)}
                <% row.tokens -> %>
                  <span title="No model of these sessions has a list price.">No price</span>
                <% true -> %>
                  Not collected
              <% end %>
            </td>
            <td class="py-2.5">
              <PeopleViz.sparkline
                id={"#{@id}-#{dom(row)}-trend"}
                weeks={row.trend}
                max={Enum.max(row.trend, fn -> 0 end)}
                label={"Calls per #{bucket(@bucket)}"}
              />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp bucket(1), do: "day"
  defp bucket(7), do: "week"
  defp bucket(days), do: "#{div(days, 7)} weeks"

  defp count(1, noun), do: "1 #{noun}"
  defp count(n, noun), do: "#{Table.count(n)} #{noun}s"

  defp dom(row), do: String.replace(row.name || row.server, ~r/[^\w-]/, "-")

  defp dim(%{name: nil, server: server}), do: [mcp_server: server]
  defp dim(%{name: name}), do: [tool: name]
end
