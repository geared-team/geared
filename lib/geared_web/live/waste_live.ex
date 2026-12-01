defmodule GearedWeb.WasteLive do
  @moduledoc """
  The sessions behind one waste node of the cost flow
  (`Geared.Analytics.CostFlow`), for the window and filters of the page
  that linked here, as a `GearedWeb.Table`. Without a kind, the sessions
  of all waste nodes: their total is the spend with no lasting code of
  the other pages (`Geared.Analytics.waste/1`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics.CostFlow
  alias GearedWeb.{PageAnswer, Table}

  @kinds %{
    "all" =>
      {"All parts",
       "Code sessions with no commit, closed and reverted pull requests, and lines rewritten within 30 days. A session with several of these counts once, with the cost of those parts."},
    "no_commit_code" =>
      {"Code sessions with no commit",
       "Sessions that edited code and made no commit. Geared counts all the spend of these sessions here."},
    "closed" =>
      {"Closed pull requests",
       "Sessions with a pull request that was closed without a merge. The cost of a session is split evenly across its pull requests."},
    "reverted" => {"Reverted", "Sessions with a merged pull request that was reverted later."},
    "rewritten" =>
      {"Rewritten within 30 days",
       "Sessions with a merged pull request whose lines are not all in the default branch at the last check in the first 30 days. The cost here is the share of lines that changed or went away."}
  }

  @doc "The columns of the table and of its CSV export."
  def columns do
    [
      %{key: "session_id", label: "Session", numeric: false, csv: & &1.session_id},
      %{key: "type", label: "Work type", numeric: false, csv: & &1.type},
      %{key: "agent", label: "Agent", numeric: false, csv: &agent_label(&1.agent)},
      %{key: "team", label: "Team", numeric: false, csv: & &1.team},
      %{key: "cost", label: "Spend with no lasting code (USD)", numeric: true, csv: & &1.cost}
    ]
  end

  @doc "All rows of the page for `params`, for the CSV export."
  def export(range, access, params) do
    kind = kind(params)
    t = table(params)
    rows = CostFlow.sessions(DateRange.filters(range, access), kind, sort: t.sort, dir: t.dir)
    {:ok, "waste-#{kind}", columns(), rows}
  end

  defp kind(params),
    do: if(Map.has_key?(@kinds, params["kind"]), do: params["kind"], else: "all")

  defp table(params), do: Table.params(params, columns(), {"cost", "desc"})

  @impl true
  def handle_params(params, _uri, socket) do
    kind = kind(params)

    authorize(socket, params, :person, fn socket ->
      filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
      {title, detail} = @kinds[kind]

      {page, table} =
        Table.fetch(table(params), fn t ->
          rows =
            CostFlow.sessions(filters, kind,
              sort: t.sort,
              dir: t.dir,
              limit: Table.limit(t),
              offset: Table.offset(t)
            )

          first = List.first(rows, %{sessions: 0, total: nil})
          %{rows: rows, total: first.sessions, cost: first.total}
        end)

      assign(socket,
        kind: kind,
        title: title,
        detail: detail,
        rows: page.rows,
        cost: page.cost,
        table: table,
        columns: Enum.filter(columns(), &(&1.key != "team" or socket.assigns.teams?)),
        # Only the code sessions with no commit come without pull request data.
        synced: if(kind != "no_commit_code", do: GearedWeb.Freshness.pull_requests())
      )
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Spend with no lasting code
        <:line>Which sessions spent money and left no lasting code?</:line>
        <:actions>
          <.button
            id="all-sessions"
            navigate={Filters.path(@range, @access, "/sessions")}
            variant="ghost"
          >
            All sessions <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
          <.button navigate={Filters.path(@range, @access, "/context")} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> Context
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range}>
        {Table.count(@table.total)} sessions spent {if @cost, do: usd(@cost), else: "$0.00"} with no lasting code {PageAnswer.window_words(
          @range
        )}.
      </PageAnswer.answer>
      <.how id="waste-how" summary={"What counts here: #{@title}"}>
        <p>{@detail}</p>
      </.how>

      <.card
        id="waste-sessions"
        title={"#{Table.count(@table.total)} sessions, #{if @cost, do: usd(@cost), else: "–"}"}
        synced={@synced}
      >
        <div class="mb-3">
          <Table.tools for="waste-table" export="waste" range={@range} total={@table.total} />
        </div>
        <div class="overflow-x-auto">
          <table id="waste-table" class="w-full text-sm">
            <thead>
              <tr>
                <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
              </tr>
            </thead>
            <tbody class="text-xs">
              <tr
                :for={row <- @rows}
                id={"waste-#{row.session_id}"}
                class="border-t border-border transition-colors hover:bg-muted"
              >
                <td class="py-2.5 pr-4">
                  <.link
                    navigate={~p"/sessions/#{row.session_id}?#{DateRange.query(@range)}"}
                    class="font-mono text-xs hover:text-accent-ink"
                  >
                    {String.slice(row.session_id, 0, 8)}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-sm">{String.capitalize(row.type || "–")}</td>
                <td class="py-2.5 pr-4 text-sm">{agent_label(row.agent)}</td>
                <td :if={@teams?} class="py-2.5 pr-4 text-sm">{row.team || "–"}</td>
                <td class="py-2.5 text-right tabular-nums">{usd(row.cost)}</td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@rows == []} />
        </div>
        <Table.pager id="waste-pager" table={@table} range={@range} />
      </.card>
    </Layouts.app>
    """
  end
end
