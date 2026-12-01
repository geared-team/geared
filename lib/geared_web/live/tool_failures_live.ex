defmodule GearedWeb.ToolFailuresLive do
  @moduledoc """
  The failures behind a failure count, grouped by error kind
  (`Geared.Analytics.ToolFailures`), as a `GearedWeb.Table`. The URL names
  the tool (`tool`) or the MCP server (`mcp_server`), and without either
  the page has the failures of all tools. Each kind links to its sessions.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics.ToolFailures
  alias GearedWeb.{PageAnswer, Table}

  @doc "The columns of the table and of its CSV export."
  def columns do
    [
      %{key: "kind", label: "Error kind", numeric: false, csv: & &1.kind},
      %{key: "failures", label: "Failures", numeric: true, csv: & &1.failures},
      %{key: "share", label: "Share of the failures", numeric: true, csv: & &1.share},
      %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
      %{key: "people", label: "People", numeric: true, csv: & &1.people}
    ]
  end

  @doc "All rows of the page for `params`, for the CSV export."
  def export(range, access, params) do
    {rows, _total} = rows(DateRange.filters(range, access), params)
    {:ok, "tool-failures", columns(), Table.sort(rows, table(params), columns())}
  end

  defp table(params), do: Table.params(params, columns(), {"failures", "desc"})

  @doc "The scope of the URL: a tool, an MCP server, or all tools."
  def scope(params) do
    for key <- [:tool, :mcp_server],
        value = params[to_string(key)],
        value not in [nil, ""],
        do: {key, value}
  end

  defp rows(filters, params) do
    %{rows: rows, total: total} = ToolFailures.kinds(filters, scope(params))
    {Enum.map(rows, &Map.put(&1, :share, if(total > 0, do: &1.failures / total))), total}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :person, fn socket ->
      filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
      {rows, total} = rows(filters, params)
      {page, t} = rows |> Table.sort(table(params), columns()) |> Table.slice(table(params))

      assign(socket,
        scope: scope(params),
        rows: page,
        failures: total,
        top:
          rows
          |> Enum.filter(&ToolFailures.named?(&1.kind))
          |> Enum.max_by(& &1.failures, fn -> nil end),
        table: t,
        columns: columns()
      )
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Tool failures
        <:line>Which errors make the tools fail?</:line>
        <:actions>
          <.button
            :if={@scope[:tool]}
            id="failure-sessions"
            navigate={Filters.path(@range, @access, "/sessions", tool_error: @scope[:tool])}
            variant="ghost"
          >
            All sessions with a failure <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar
        range={@range}
        access={@access}
        teams={@known_teams}
        dims={["tool", "mcp_server"]}
      />

      <PageAnswer.answer range={@range}>
        {answer(@scope, @failures, @top, @range)}
      </PageAnswer.answer>
      <.how id="tool-failures-how">
        <p>
          The agent sends an error type with a failed tool call, such as ShellError. Geared groups the spellings of one type into one kind, and never stores the error message.
        </p>
      </.how>

      <.card id="tool-failures" title={"#{Table.count(@failures)} failures"}>
        <div :if={@rows != []} class="mb-3">
          <Table.tools
            for="tool-failures-table"
            export="tool-failures"
            range={@range}
            total={@table.total}
          />
        </div>
        <div :if={@rows != []} class="overflow-x-auto">
          <table id="tool-failures-table" class="w-full text-sm">
            <thead>
              <tr>
                <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={row <- @rows}
                id={"kind-#{String.replace(row.kind, ~r/[^\w-]/, "-")}"}
                class="border-t border-border transition-colors hover:bg-muted"
              >
                <td class="py-2.5 pr-4 font-medium">{row.kind}</td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  <.link
                    :if={row.sessions}
                    navigate={
                      Filters.path(@range, @access, "/sessions", session_dims(@scope, row.kind))
                    }
                    class="underline decoration-border underline-offset-2 hover:text-accent-ink"
                  >
                    {Table.count(row.failures)}
                  </.link>
                  <span :if={!row.sessions}>{Table.count(row.failures)}</span>
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {if row.share, do: GearedWeb.Metrics.percent_tenths(row.share), else: "–"}
                </td>
                <td class="py-2.5 pr-4 text-right tabular-nums">
                  {if row.sessions, do: Table.count(row.sessions), else: "–"}
                </td>
                <td class="py-2.5 text-right tabular-nums">
                  {if row.people, do: Table.count(row.people), else: "–"}
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <Table.pager :if={@rows != []} id="tool-failures-pager" table={@table} range={@range} />
        <.empty :if={@rows == []}>No failed tool call in this period.</.empty>
        <p class="mt-3 text-xs text-muted-foreground">
          No error type: the agent sent none. Codex sends no error type. {ToolFailures.not_recorded()}: failures from before the raw data expired, which keep only their count.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  @doc "The error kind with a name that has the most failures, or nil."
  def top_kind(rows),
    do:
      rows
      |> Enum.filter(&ToolFailures.named?(&1.kind))
      |> Enum.max_by(& &1.failures, fn -> nil end)

  @doc """
  The answer line: the failures in the scope and their most common kind
  with a name (`top`), or that none of them has an error type.
  """
  def answer(scope, total, top, range) do
    lead = "#{title(scope)}: #{Table.count(total)} #{PageAnswer.window_words(range)}."

    cond do
      total == 0 ->
        lead

      top == nil ->
        "#{lead} None of them has an error type."

      true ->
        "#{lead} The most common error kind is #{top.kind}, with #{Table.count(top.failures)} (#{round(top.failures * 100 / total)}%)."
    end
  end

  defp title(tool: tool), do: "Failures of #{tool}"
  defp title(mcp_server: server), do: "Failures of the MCP server #{server}"
  defp title(_scope), do: "Failures of all tools"

  # The sessions page reads the tool as `tool_error`, the sessions with a
  # failure of the tool, and the kind in the same scope.
  defp session_dims(scope, kind),
    do: [tool_error: scope[:tool], mcp_server: scope[:mcp_server], error_kind: kind]
end
