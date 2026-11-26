defmodule GearedWeb.WasteLive do
  @moduledoc """
  The sessions behind one waste node of the cost flow
  (`Geared.Analytics.CostFlow`), for the window and filters of the page
  that linked here.
  """

  use GearedWeb, :live_view

  alias Geared.Analytics.CostFlow

  @kinds %{
    "no_commit_code" =>
      {"Code sessions with no commit",
       "Sessions that edited code, with no commit. All their spend is waste."},
    "closed" =>
      {"Closed pull requests",
       "Sessions with a pull request that was closed without a merge. The cost of a session is split evenly across its pull requests."},
    "reverted" =>
      {"Reverted pull requests", "Sessions with a merged pull request that was reverted later."},
    "rewritten" =>
      {"Code rewritten within 30 days",
       "Sessions with a merged pull request whose lines are not all in the default branch at the last check in the first 30 days. The cost here is the share of lines that changed or went away."}
  }

  @impl true
  def handle_params(params, _uri, socket) do
    kind = if Map.has_key?(@kinds, params["kind"]), do: params["kind"], else: "no_commit_code"
    now = DateTime.utc_now()
    until = time(params["to"], now)
    since = time(params["from"], DateTime.add(until, -30 * 86_400))

    authorize(socket, params, :person, fn socket ->
      filters = Map.merge(socket.assigns.access, %{since: since, until: until})
      rows = CostFlow.sessions(filters, kind)
      {title, detail} = @kinds[kind]

      assign(socket,
        withheld: Geared.Analytics.Privacy.withheld?(filters),
        kind: kind,
        title: title,
        detail: detail,
        since: since,
        until: until,
        rows: rows,
        count: rows |> List.first(%{}) |> Map.get(:sessions, 0),
        total: rows |> List.first(%{}) |> Map.get(:total, 0.0)
      )
    end)
  end

  defp time(value, default) do
    with v when is_binary(v) <- value,
         {unix, ""} <- Integer.parse(v),
         {:ok, t} <- DateTime.from_unix(unix) do
      t
    else
      _ -> default
    end
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)
  def render(%{withheld: true} = assigns), do: Layouts.withheld(assigns, "/waste")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Waste">
        {@title}
        <:subtitle>
          {Calendar.strftime(@since, "%b %-d")} to {Calendar.strftime(@until, "%b %-d")}. {@detail}
        </:subtitle>
        <:actions>
          <.button navigate={~p"/"} variant="ghost">
            <.icon name="hero-arrow-left-micro" class="size-4" /> Overview
          </.button>
        </:actions>
      </.page_header>

      <.card id="waste-sessions" title={"#{@count} sessions, #{usd(@total)}"}>
        <div class="overflow-x-auto">
          <table class="w-full text-sm">
            <thead>
              <tr>
                <.th>Session</.th>
                <.th>Work type</.th>
                <.th>Agent</.th>
                <.th>Team</.th>
                <.th numeric>Waste, USD</.th>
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
                    navigate={~p"/sessions/#{row.session_id}"}
                    class="font-mono text-xs hover:text-accent-ink"
                  >
                    {String.slice(row.session_id, 0, 8)}
                  </.link>
                </td>
                <td class="py-2.5 pr-4 text-sm">{String.capitalize(row.type || "–")}</td>
                <td class="py-2.5 pr-4 text-sm">{agent_label(row.agent)}</td>
                <td class="py-2.5 pr-4 text-sm">{row.team || "–"}</td>
                <td class="py-2.5 text-right tabular-nums">{usd(row.cost)}</td>
              </tr>
            </tbody>
          </table>
          <.empty :if={@rows == []} />
        </div>
        <p :if={@count > length(@rows)} class="mt-3 text-xs text-muted-foreground">
          The list shows the {length(@rows)} sessions with the most waste.
        </p>
      </.card>
    </Layouts.app>
    """
  end
end
