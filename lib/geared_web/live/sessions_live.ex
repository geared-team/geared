defmodule GearedWeb.SessionsLive do
  @moduledoc """
  The list of sessions (`Geared.Analytics.SessionList`) as a
  `GearedWeb.Table`, with filters for the team, the agent, the mode and the
  outcome, next to the range and the person of the URL. The table shows
  the columns that a reader needs to pick a session (`table_columns/0`).
  The CSV export has all columns (`columns/0`). Each row links to its
  session and person. A member sees only their own sessions
  (`Geared.Accounts.analytics_filters/3`).

  The dimensions of a drill link (`GearedWeb.Filters.path/4`) narrow the
  list to the sessions behind a count of another page. Each dimension gets
  its sessions from the module that made the count, so the list has the
  rows of that count (`drilled/2`). A drill from failures or approvals
  opens each session with only its failed calls and approvals
  (`?only=failed` of `GearedWeb.SessionLive`).

  A model, a repository or an issue splits the cost of a session, so the cost of
  its sessions can be more than the cost on its spend row. A drill with one
  of them gets the part of each session too, and the answer starts with
  the cost on the row, then the whole cost of the sessions. With two of
  them, the rollups do not have the cost of the pair, and the answer has
  only the whole cost.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.Analytics

  alias Geared.Analytics.{
    Delivery,
    Mcp,
    Permissions,
    SessionList,
    Skills,
    Subagents,
    ToolFailures
  }

  alias GearedWeb.Table

  @modes [{"Interactive", "interactive"}, {"Autonomous", "autonomous"}]
  @outcomes [
    {"Pull request", "pull_request"},
    {"Commit, no pull request", "commit"},
    {"No commit", "no_commit"}
  ]
  @filters ~w(agent mode outcome)
  @dims ~w(skill approval tool_error error_kind tool mcp_server subagent model repo issue mode outcome)
  @failure_dims ~w(approval tool_error error_kind)

  @doc "The columns of the table and of its CSV export."
  def columns do
    [
      %{key: "session_id", label: "Session", numeric: false, csv: & &1.session_id},
      %{key: "started", label: "Start", numeric: false, csv: & &1.started_local},
      %{key: "person", label: "Person", numeric: false, csv: & &1.person},
      %{key: "team", label: "Team", numeric: false, csv: & &1.team},
      %{key: "agent", label: "Agent", numeric: false, csv: &agent_label(&1.agent)},
      %{key: "model", label: "Main model", numeric: false, csv: & &1.model},
      %{key: "mode", label: "Mode", numeric: false, csv: &mode_label(&1.mode)},
      %{key: "outcome", label: "Outcome", numeric: false, csv: &outcome_label(&1.outcome)},
      %{key: "duration", label: "Duration (min)", numeric: true, csv: &minutes(&1.duration)},
      %{key: "human", label: "Human time (min)", numeric: true, csv: &minutes(&1.human)},
      %{key: "cost", label: "Cost (USD)", numeric: true, csv: & &1.cost},
      %{key: "estimated", label: "Estimated (USD)", numeric: true, csv: &(&1.estimated || 0.0)},
      %{key: "commits", label: "Commits", numeric: true, csv: & &1.commits},
      %{key: "pull_requests", label: "Pull requests", numeric: true, csv: & &1.pull_requests}
    ]
  end

  # The columns of the table on the page. Duration is the seventh column,
  # because the long sessions finding opens this list sorted by it.
  @table_columns ~w(started person agent model outcome cost duration)

  @doc "The columns of the table on the page, a part of `columns/0`."
  def table_columns, do: Enum.filter(columns(), &(&1.key in @table_columns))

  @doc "All rows of the page for `params`, for the CSV export."
  def export(range, access, params) do
    t = table(params)
    filters = DateRange.filters(range, access)
    page = SessionList.list(filters, options(filters, params) ++ [sort: t.sort, dir: t.dir])
    {:ok, "sessions", columns(), page.rows}
  end

  defp table(params), do: Table.params(params, columns(), {"started", "desc"})

  defp options(filters, params) do
    drill = drilled(filters, params)

    [
      mode: if(params["mode"] in SessionList.modes(), do: params["mode"]),
      outcome: if(params["outcome"] in SessionList.outcomes(), do: params["outcome"]),
      sessions: drill.sessions,
      shares: drill.shared && drill.shared.costs,
      shared: drill.shared && drill.shared.name,
      about: drill.about
    ]
  end

  # The drill of `params`:
  #
  # - `sessions`: the sessions of the drill dimensions, nil without one.
  #   Several dimensions give the sessions in all of them.
  # - `shared`: the split dimension, `%{name, costs}` with the part of the
  #   cost of each session, nil without exactly one. A split dimension
  #   gives a map of sessions to costs.
  # - `about`: what the sessions have in common, one phrase for each
  #   dimension, for the answer. The split dimension leads the answer, so
  #   it has no phrase.
  defp drilled(filters, params) do
    sources = [
      {"skill", &Skills.session_ids(filters, &1), &"that ran the skill #{&1}"},
      {"approval", &approval_sessions(filters, &1), &"with an approval by hand of #{&1}"},
      {"tool_error", &Analytics.tool_error_sessions(filters, &1), &"with a failed #{&1} call"},
      {"tool", &Analytics.tool_sessions(filters, &1), &"that called #{&1}"},
      {"mcp_server", &Mcp.session_ids(filters, &1), &"that used the MCP server #{&1}"},
      {"subagent", &Subagents.session_ids(filters, &1), &"that ran the subagent #{&1}"},
      {"error_kind",
       &ToolFailures.session_ids(
         filters,
         GearedWeb.ToolFailuresLive.scope(tool_scope(params)),
         &1
       ), &"with the error kind #{&1}"},
      {"model", &Analytics.model_session_costs(filters, &1), &"that used #{&1}"},
      {"repo", &Delivery.split_session_costs(filters, "repo", &1), &"that worked in #{&1}"},
      {"issue", &Delivery.split_session_costs(filters, "issue", &1),
       &"with a pull request for #{&1}"}
    ]

    drills =
      for {key, f, phrase} <- sources,
          value = blank(params[key]),
          do: %{key: key, name: value, found: f.(value), phrase: phrase.(value)}

    sessions =
      case Enum.map(drills, &MapSet.new(ids(&1.found))) do
        [] -> nil
        [first | rest] -> rest |> Enum.reduce(first, &MapSet.intersection/2) |> MapSet.to_list()
      end

    shared =
      case Enum.filter(drills, &is_map(&1.found)) do
        [split] -> %{key: split.key, name: split.name, costs: split.found}
        _none_or_two -> nil
      end

    about = for d <- drills, shared == nil or d.key != shared.key, do: d.phrase

    %{sessions: sessions, shared: shared, about: about}
  end

  defp ids(costs) when is_map(costs), do: Map.keys(costs)
  defp ids(ids), do: ids

  # The failures of an error kind are those of the tool or the MCP server
  # of the same link.
  defp tool_scope(params),
    do: %{"tool" => params["tool_error"], "mcp_server" => params["mcp_server"]}

  # `approval` is a tool and an optional command prefix: "Bash git status".
  # A tool name has no space. A tool alone is the row of the tool without a
  # known command on the permissions page.
  defp approval_sessions(filters, approval) do
    case String.split(approval, " ", parts: 2) do
      [tool, command] -> Permissions.session_ids(filters, tool, command)
      [tool] -> Permissions.session_ids(filters, tool, nil)
    end
  end

  defp blank(value) when value in [nil, ""], do: nil
  defp blank(value) when is_binary(value), do: value
  defp blank(_value), do: nil

  defp minutes(seconds), do: Float.round(seconds / 60, 1)

  defp mode_label(mode), do: @modes |> Enum.find(&(elem(&1, 1) == mode)) |> elem(0)
  defp outcome_label(outcome), do: @outcomes |> Enum.find(&(elem(&1, 1) == outcome)) |> elem(0)

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :person, fn socket ->
      filters = DateRange.filters(socket.assigns.range, socket.assigns.access)
      opts = options(filters, params)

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
        share: page.share && %{name: opts[:shared], cost: page.share},
        about: opts[:about],
        estimated: page.estimated,
        table: table,
        form:
          to_form(
            Map.merge(
              selected,
              Map.new(Keyword.take(opts, [:mode, :outcome]), fn {k, v} -> {"#{k}", v || ""} end)
            )
          ),
        agents: Analytics.agents(),
        session_query:
          if(Enum.any?(@failure_dims, &blank(params[&1])), do: %{only: "failed"}, else: %{})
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
      <.page_header>
        Sessions
      </.page_header>

      <GearedWeb.PageAnswer.answer range={@range}>
        {answer(sessions(@table.total, @about), @cost, @share, @range)}
      </GearedWeb.PageAnswer.answer>

      <.form
        for={@form}
        id="session-filters"
        phx-change="filter"
        class="grid grid-cols-2 gap-x-3 sm:grid-cols-3"
      >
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

      <Filters.bar
        range={@range}
        access={@access}
        teams={@known_teams}
        dims={dims()}
        labels={labels()}
      />

      <.card id="sessions" title="Session details">
        <div class="mb-3">
          <Table.tools for="sessions-table" export="sessions" range={@range} total={@table.total} />
        </div>
        <.sessions_table
          id="sessions-table"
          rows={@rows}
          table={@table}
          range={@range}
          session_query={@session_query}
        />
        <Table.pager id="sessions-pager" table={@table} range={@range} />
        <p class="mt-3 text-xs text-muted-foreground">
          The start, the duration and the cost count only the part of each session in this range. The export has all columns.
        </p>
        <p
          :if={(@estimated || 0) > 0}
          id="sessions-estimated"
          class="mt-1 text-xs text-muted-foreground"
        >
          {usd(@estimated)} of the cost is an estimate from tokens and list prices. These sessions show "estimated" under the cost.
        </p>
      </.card>
    </Layouts.app>
    """
  end

  # The sessions of the answer: the count and what a drill gives them in
  # common, "59 sessions with a failed WebFetch call".
  defp sessions(total, []), do: count(total)
  defp sessions(total, about), do: count(total) <> " " <> Enum.join(about, " and ")

  # The answer: the sessions of the filters and their cost. A drill with a
  # split dimension starts with its cost, and gives the whole cost of the
  # sessions when it is more.
  defp answer(sessions, nil, _share, range),
    do: "#{sessions} ran #{GearedWeb.PageAnswer.window_words(range)}, with no known cost."

  defp answer(sessions, cost, nil, range),
    do: "#{sessions} cost #{usd(cost)} #{GearedWeb.PageAnswer.window_words(range)}."

  defp answer(sessions, cost, share, range) do
    start =
      "#{share.name} cost #{usd(share.cost)} in #{sessions} #{GearedWeb.PageAnswer.window_words(range)}."

    if usd(cost) == usd(share.cost),
      do: start,
      else: start <> " These sessions cost #{usd(cost)} in all."
  end

  defp count(1), do: "1 session"
  defp count(n), do: "#{Table.count(n)} sessions"

  defp modes, do: @modes
  defp outcomes, do: @outcomes
  defp dims, do: @dims

  defp labels do
    for {key, list} <- [{"mode", @modes}, {"outcome", @outcomes}],
        {label, value} <- list,
        into: %{},
        do: {{key, value}, label}
  end

  @doc """
  The table of sessions rows, with the columns of `table_columns/0`. The
  start links to the session. With `table`, the headers sort the rows.
  The person page shows its first rows without it.
  """
  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :table, Table, default: nil
  attr :teams?, :boolean, default: false, doc: "not used: the table has no team column"
  attr :session_query, :map, default: %{}, doc: "more params of the session links"

  def sessions_table(assigns) do
    assigns =
      assign(assigns, columns: table_columns(), query: Filters.page_query(assigns.range))

    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} phx-hook="MobileTable" class="w-full text-sm">
        <thead>
          <tr>
            <%= for c <- @columns do %>
              <Table.header :if={@table} column={c} table={@table} range={@range} />
              <.th :if={!@table} numeric={c.numeric}>{c.label}</.th>
            <% end %>
          </tr>
        </thead>
        <tbody id={"#{@id}-rows"} phx-hook=".SessionRows" class="text-xs">
          <tr
            :for={row <- @rows}
            id={"session-#{row.session_id}"}
            class="cursor-pointer border-t border-border transition-colors hover:bg-muted focus-within:bg-muted"
          >
            <td
              :for={c <- @columns}
              data-summary={c.key in ["person", "cost"]}
              class={["py-2.5 pr-4 last:pr-0", c.numeric && "text-right tabular-nums"]}
            >
              <Table.mobile_toggle
                :if={c.key == "started"}
                id={"session-details-#{row.session_id}"}
                label={Calendar.strftime(row.started_local, "%b %-d, %H:%M")}
              />
              <.cell key={c.key} row={row} query={@query} session_query={@session_query} />
            </td>
          </tr>
        </tbody>
      </table>
      <script :type={Phoenix.LiveView.ColocatedHook} name=".SessionRows">
        export default {
          mounted() {
            this.el.addEventListener("click", event => {
              if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey ||
                  event.altKey || event.shiftKey || event.target.closest("a, button") ||
                  !window.getSelection().isCollapsed) return

              event.target.closest("tr")?.querySelector("[data-session-link]")?.click()
            })
          }
        }
      </script>
      <.empty :if={@rows == []} range={@range} />
    </div>
    """
  end

  attr :key, :string, required: true
  attr :row, :map, required: true
  attr :query, :map, required: true
  attr :session_query, :map, required: true

  defp cell(%{key: "started"} = assigns) do
    ~H"""
    <.link
      data-session-link
      navigate={~p"/sessions/#{@row.session_id}?#{Map.merge(@query, @session_query)}"}
      class="whitespace-nowrap font-medium underline decoration-border underline-offset-2 hover:text-accent-ink"
    >
      {Calendar.strftime(@row.started_local, "%b %-d, %H:%M")}
    </.link>
    """
  end

  defp cell(%{key: "person"} = assigns) do
    ~H"""
    <.link
      :if={@row.person}
      navigate={~p"/people/#{@row.person}?#{@query}"}
      class="hover:text-accent-ink"
    >
      {@row.person |> String.split("@") |> hd()}
    </.link>
    <span :if={!@row.person} class="text-muted-foreground">–</span>
    """
  end

  defp cell(%{key: "agent"} = assigns), do: ~H"{agent_label(@row.agent)}"

  defp cell(%{key: "model"} = assigns) do
    ~H"""
    <span class="font-mono">{@row.model || "–"}</span>
    <span
      :if={@row.other_models != []}
      class="block text-muted-foreground"
      title={Enum.join(@row.other_models, ", ")}
    >
      +{length(@row.other_models)} more
    </span>
    """
  end

  defp cell(%{key: "outcome"} = assigns), do: ~H"{outcome_label(@row.outcome)}"

  defp cell(%{key: "cost"} = assigns) do
    ~H"""
    {if @row.cost, do: usd(@row.cost), else: "–"}
    <span
      :if={(@row.estimated || 0) > 0}
      id={"estimated-#{@row.session_id}"}
      class="block text-muted-foreground"
      title="Estimated from tokens and list prices"
    >
      estimated
    </span>
    """
  end

  defp cell(%{key: "duration"} = assigns), do: ~H"{minutes(@row.duration)}"
end
