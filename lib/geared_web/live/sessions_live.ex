defmodule GearedWeb.SessionsLive do
  @moduledoc """
  The list of sessions (`Geared.Analytics.SessionList`) as a
  `GearedWeb.Table`, with filters for the team, the agent, the mode and the
  outcome, next to the range and the person of the URL. Each row links to
  its session, person and team. A member sees only their own sessions
  (`Geared.Accounts.analytics_filters/3`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics
  alias Geared.Analytics.SessionList
  alias GearedWeb.Table

  @modes [{"Interactive", "interactive"}, {"Autonomous", "autonomous"}]
  @outcomes [
    {"Pull request", "pull_request"},
    {"Commit, no pull request", "commit"},
    {"No commit", "no_commit"}
  ]
  @filters ~w(team agent mode outcome)

  @doc "The columns of the table and of its CSV export."
  def columns do
    [
      %{key: "session_id", label: "Session", numeric: false, csv: & &1.session_id},
      %{key: "started", label: "Start", numeric: false, csv: & &1.started_local},
      %{key: "person", label: "Person", numeric: false, csv: & &1.person},
      %{key: "team", label: "Team", numeric: false, csv: & &1.team},
      %{key: "agent", label: "Agent", numeric: false, csv: &agent_label(&1.agent)},
      %{key: "mode", label: "Mode", numeric: false, csv: &mode_label(&1.mode)},
      %{key: "duration", label: "Duration (min)", numeric: true, csv: &minutes(&1.duration)},
      %{key: "human", label: "Human time (min)", numeric: true, csv: &minutes(&1.human)},
      %{key: "cost", label: "Cost (USD)", numeric: true, csv: & &1.cost},
      %{key: "commits", label: "Commits", numeric: true, csv: & &1.commits},
      %{key: "pull_requests", label: "Pull requests", numeric: true, csv: & &1.pull_requests}
    ]
  end

  @doc "All rows of the page for `params`, for the CSV export."
  def export(range, access, params) do
    t = table(params)
    filters = DateRange.filters(range, access)
    page = SessionList.list(filters, options(params) ++ [sort: t.sort, dir: t.dir])
    {:ok, "sessions", columns(), page.rows}
  end

  defp table(params), do: Table.params(params, columns(), {"started", "desc"})

  defp options(params) do
    [
      mode: if(params["mode"] in SessionList.modes(), do: params["mode"]),
      outcome: if(params["outcome"] in SessionList.outcomes(), do: params["outcome"])
    ]
  end

  defp minutes(seconds), do: Float.round(seconds / 60, 1)

  defp mode_label(mode), do: @modes |> Enum.find(&(elem(&1, 1) == mode)) |> elem(0)

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :person, fn socket ->
      filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
      opts = options(params)

      {page, table} =
        Table.fetch(table(params), fn t ->
          SessionList.list(
            filters,
            opts ++ [sort: t.sort, dir: t.dir, limit: Table.limit(t), offset: Table.offset(t)]
          )
        end)

      selected = Map.new(@filters, &{&1, params[&1] || ""})

      assign(socket,
        rows: page.rows,
        cost: page.cost,
        table: table,
        form: to_form(Map.merge(selected, Map.new(opts, fn {k, v} -> {"#{k}", v || ""} end))),
        teams: Analytics.teams(socket.assigns.current_scope.teams),
        agents: Analytics.agents(),
        member?: socket.assigns.current_scope.role == "member"
      )
    end)
  end

  @impl true
  def handle_event("filter", params, socket) do
    changes =
      for key <- @filters, into: %{"page" => nil} do
        {key, if(params[key] in [nil, ""], do: nil, else: params[key])}
      end

    {:noreply, push_patch(socket, to: Table.with_query(socket.assigns.range, changes))}
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Sessions">
        All sessions
        <:subtitle>
          {DateRange.label(@range)}. The start, the duration, the human time and the cost count only the part of each session in this range.
        </:subtitle>
      </.page_header>

      <.form
        for={@form}
        id="session-filters"
        phx-change="filter"
        class="grid grid-cols-2 gap-x-3 sm:grid-cols-4"
      >
        <.input
          field={@form[:team]}
          type="select"
          label="Team"
          options={[{"All teams", ""} | @teams]}
        />
        <.input
          field={@form[:agent]}
          type="select"
          label="Agent"
          options={[{"All agents", ""} | Enum.map(@agents, &{agent_label(&1), &1})]}
        />
        <.input field={@form[:mode]} type="select" label="Mode" options={[{"All", ""} | modes()]} />
        <.input
          field={@form[:outcome]}
          type="select"
          label="Outcome"
          options={[{"All", ""} | outcomes()]}
        />
      </.form>

      <p :if={@access.person && !@member?} id="person-filter" class="flex items-center gap-2 text-sm">
        <span class="inline-flex items-center gap-1.5 rounded-lg border border-input px-2.5 py-1">
          Person: {@access.person}
          <.link
            patch={Table.with_query(@range, person: nil, page: nil)}
            aria-label="Remove the person filter"
            class="text-muted-foreground hover:text-foreground"
          >
            <.icon name="hero-x-mark-micro" class="size-4" />
          </.link>
        </span>
      </p>

      <.card
        id="sessions"
        title={"#{Table.count(@table.total)} sessions, #{if @cost, do: usd(@cost), else: "–"}"}
      >
        <div class="mb-3">
          <Table.tools for="sessions-table" export="sessions" range={@range} total={@table.total} />
        </div>
        <.sessions_table id="sessions-table" rows={@rows} table={@table} range={@range} />
        <Table.pager id="sessions-pager" table={@table} range={@range} />
      </.card>
    </Layouts.app>
    """
  end

  defp modes, do: @modes
  defp outcomes, do: @outcomes

  @doc """
  The table of sessions rows. With `table`, the headers sort the rows.
  The person page shows its first rows without it.
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :table, Table, default: nil

  def sessions_table(assigns) do
    assigns = assign(assigns, columns: columns(), query: DateRange.query(assigns.range))

    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} class="w-full text-sm">
        <thead>
          <tr>
            <%= for c <- @columns do %>
              <Table.header :if={@table} column={c} table={@table} range={@range} />
              <.th :if={!@table} numeric={c.numeric}>{c.label}</.th>
            <% end %>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @rows}
            id={"session-#{row.session_id}"}
            class="border-t border-border transition-colors hover:bg-muted"
          >
            <td class="py-2.5 pr-4">
              <.link
                navigate={~p"/sessions/#{row.session_id}?#{@query}"}
                class="font-mono text-xs hover:text-accent-ink"
              >
                {String.slice(row.session_id, 0, 8)}
              </.link>
            </td>
            <td class="whitespace-nowrap py-2.5 pr-4 text-muted-foreground">
              {Calendar.strftime(row.started_local, "%b %-d, %H:%M")}
            </td>
            <td class="py-2.5 pr-4">
              <.link
                :if={row.person}
                navigate={~p"/people/#{row.person}?#{@query}"}
                class="hover:text-accent-ink"
              >
                {row.person |> String.split("@") |> hd()}
              </.link>
              <span :if={!row.person} class="text-muted-foreground">–</span>
            </td>
            <td class="py-2.5 pr-4">
              <.link
                :if={row.team}
                navigate={~p"/?#{Map.put(@query, :team, row.team)}"}
                class="hover:text-accent-ink"
              >
                {row.team}
              </.link>
              <span :if={!row.team} class="text-muted-foreground">–</span>
            </td>
            <td class="py-2.5 pr-4">{agent_label(row.agent)}</td>
            <td class="py-2.5 pr-4">{mode_label(row.mode)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{minutes(row.duration)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{minutes(row.human)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {if row.cost, do: usd(row.cost), else: "–"}
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{row.commits}</td>
            <td class="py-2.5 text-right tabular-nums">{row.pull_requests}</td>
          </tr>
        </tbody>
      </table>
      <.empty :if={@rows == []} />
    </div>
    """
  end
end
