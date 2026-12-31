defmodule GearedWeb.WasteLive do
  @moduledoc """
  The sessions behind a token cost outcome or a waste node of the cost flow
  (`Geared.Analytics.CostFlow`), for the window and filters of the page
  that linked here, as a `GearedWeb.Table`. Without a kind, the sessions
  of all waste nodes: their total is the token cost that never reached main
  on the other pages (`Geared.Analytics.waste/1`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics.CostFlow
  alias GearedWeb.{PageAnswer, Table}

  @outcomes %{
    "total" => "All main sessions with recorded token cost.",
    "merged" => "Sessions linked to merged pull requests.",
    "in_progress" =>
      "Sessions with open or unsynced pull requests, or commits without a linked pull request.",
    "closed" => "Sessions linked to pull requests that closed without a merge.",
    "no_commit_code" => "Sessions with code edits and no recorded commit or pull request.",
    "no_commit_other" =>
      "Research, reading, operations or chat with no recorded commit or pull request."
  }

  @kinds %{
    "all" =>
      {"All parts",
       "Code sessions with no commit, and closed pull requests. A session with both counts once, with the cost of both parts."},
    "no_commit_code" =>
      {"Code sessions with no commit",
       "Sessions that edited code and made no commit. Geared counts all the token cost of these sessions here."},
    "closed" =>
      {"Closed pull requests",
       "Sessions with a pull request that was closed without a merge. The cost of a session is split evenly across its pull requests."}
  }

  defp columns(outcomes?) do
    [
      %{key: "session_id", label: "Session", numeric: false, csv: & &1.session_id},
      %{key: "type", label: "Work type", numeric: false, csv: & &1.type},
      %{key: "agent", label: "Agent", numeric: false, csv: &agent_label(&1.agent)},
      %{key: "team", label: "Team", numeric: false, csv: & &1.team},
      %{
        key: "cost",
        label:
          if(outcomes?, do: "Token cost (USD)", else: "Token cost that never reached main (USD)"),
        numeric: true,
        csv: & &1.cost
      }
    ]
  end

  @doc "All rows of the page for `params`, for the CSV export."
  def export(range, access, params) do
    outcomes? = params["table"] == "outcomes"
    {kind, _, _} = selection(params, outcomes?)
    columns = columns(outcomes?)
    t = table(params, columns)
    rows = CostFlow.sessions(DateRange.filters(range, access), kind, sort: t.sort, dir: t.dir)
    file = if outcomes?, do: "outcomes", else: "waste"
    {:ok, "#{file}-#{kind}", columns, rows}
  end

  defp selection(params, true) do
    kind = if Map.has_key?(@outcomes, params["kind"]), do: params["kind"], else: "total"
    {kind, GearedWeb.CostViz.outcome_label(kind), @outcomes[kind]}
  end

  defp selection(params, false) do
    kind = if Map.has_key?(@kinds, params["kind"]), do: params["kind"], else: "all"
    {title, detail} = @kinds[kind]
    {kind, title, detail}
  end

  defp table(params, columns), do: Table.params(params, columns, {"cost", "desc"})

  @impl true
  def handle_params(params, _uri, socket) do
    outcomes? = socket.assigns.live_action == :outcomes
    {kind, title, detail} = selection(params, outcomes?)
    columns = columns(outcomes?)

    authorize(socket, params, :person, fn socket ->
      filters = DateRange.filters(socket.assigns.range, socket.assigns.access)

      {page, table} =
        Table.fetch(table(params, columns), fn t ->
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
        outcomes?: outcomes?,
        title: title,
        detail: detail,
        rows: page.rows,
        cost: page.cost,
        table: table,
        columns: Enum.filter(columns, &(&1.key != "team" or socket.assigns.teams?)),
        synced:
          if(kind not in ["no_commit_code", "no_commit_other"],
            do: GearedWeb.Freshness.pull_requests()
          )
      )
    end)
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        {if @outcomes?,
          do: "Token cost by outcome · #{@title}",
          else: "Token cost that never reached main"}
        <:actions>
          <.button
            id="all-sessions"
            navigate={Filters.path(@range, @access, "/sessions")}
            variant="ghost"
          >
            All sessions <.icon name="hero-arrow-right-micro" class="size-4" />
          </.button>
          <.button
            :if={@outcomes?}
            navigate={Filters.path(@range, @access, "/#spend-outcomes")}
            variant="ghost"
          >
            <.icon name="hero-arrow-left-micro" class="size-4" /> Home
          </.button>
          <.button
            :if={!@outcomes?}
            navigate={Filters.path(@range, @access, "/spend")}
            variant="ghost"
          >
            <.icon name="hero-arrow-left-micro" class="size-4" /> Token cost
          </.button>
        </:actions>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range}>
        <%= if @outcomes? do %>
          {usd(@cost || 0)} across {Table.count(@table.total)} {if @table.total == 1,
            do: "session",
            else: "sessions"} {PageAnswer.window_words(@range)}.
        <% else %>
          {Table.count(@table.total)} sessions had a token cost of {if @cost,
            do: usd(@cost),
            else: "$0.00"} on code that never reached main {PageAnswer.window_words(@range)}.
        <% end %>
      </PageAnswer.answer>
      <.how id="waste-how" summary={"What counts here: #{@title}"}>
        <p>{@detail}</p>
        <p :if={@outcomes?}>
          Geared splits session costs equally across linked PRs. The table shows only the share for this outcome.
        </p>
      </.how>

      <.card
        id="waste-sessions"
        title={"#{Table.count(@table.total)} sessions, #{if @cost, do: usd(@cost), else: "–"}"}
        synced={@synced}
      >
        <div class="mb-3">
          <Table.tools
            for="waste-table"
            export={if @outcomes?, do: "outcomes", else: "waste"}
            range={@range}
            total={@table.total}
          />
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
          <.empty :if={@rows == []} range={@range} />
        </div>
        <Table.pager id="waste-pager" table={@table} range={@range} />
      </.card>
    </Layouts.app>
    """
  end
end
