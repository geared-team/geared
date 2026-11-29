defmodule GearedWeb.DriversLive do
  @moduledoc """
  Which practices go with better Leverage, Cost and Slip: the rank
  correlation over the team weeks (`Geared.Analytics.Drivers`). Only admins
  and leads can open it (`GearedWeb.UserAuth`), as for the team views of
  the people page.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "90d"}

  alias Geared.Analytics.{Drivers, TeamWeeks}
  alias GearedWeb.StatViz

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(_params, _uri, socket) do
    authorize(socket, %{}, :team, &load/1)
  end

  defp load(socket) do
    # The whole team weeks inside the window.
    range = socket.assigns.range
    %{until: until} = DateRange.filters(range, %{})
    weeks = max(round(DateRange.days(range) / 7), 1)
    rows = Drivers.team_weeks(socket.assigns.access, weeks, until)

    assign(socket,
      weeks: weeks,
      team_weeks: length(rows),
      cells: Drivers.matrix(rows),
      mode_gap:
        if(Enum.all?(rows, &is_nil(&1.plan_share)),
          do:
            Geared.Analytics.Health.gap(
              DateRange.filters(range, socket.assigns.access),
              :permission_mode
            )
        ),
      selected: nil,
      synced: GearedWeb.Freshness.pull_requests()
    )
  end

  @impl true
  def handle_event("cell", %{"practice" => p, "outcome" => o}, socket) do
    key =
      Enum.find_value(Map.keys(socket.assigns.cells), fn {a, b} = k ->
        if Atom.to_string(a) == p and Atom.to_string(b) == o, do: k
      end)

    {:noreply, assign(socket, selected: key)}
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Drivers">
        Practices and outcomes
        <:subtitle>
          The rank correlation of each practice with Leverage, Cost and Slip, over the weeks of each team.
        </:subtitle>
      </.page_header>

      <GearedWeb.Freshness.pull_requests_line id="pull-requests-synced" data={@synced} />

      <.card id="drivers" title="Practices against outcomes">
        <div class="mb-3 flex flex-wrap items-center gap-2">
          <span
            id="not-proof"
            class="rounded-md bg-warning/15 px-2 py-0.5 text-xs font-semibold text-warning"
          >
            Correlation, not proof
          </span>
          <span class="text-xs text-muted-foreground">
            {@team_weeks} team weeks. Select a cell to see its team weeks.
          </span>
        </div>
        <p
          :if={@team_weeks < Drivers.min_team_weeks()}
          id="not-enough"
          class="mb-3 flex items-start gap-2 rounded-lg bg-muted px-3 py-2 text-sm text-muted-foreground"
        >
          <.icon name="hero-information-circle-micro" class="mt-0.5 size-4 shrink-0" />
          <span>
            Not enough data: a cell needs {Drivers.min_team_weeks()} team weeks. Choose a longer range, or wait for more data.
          </span>
        </p>
        <StatViz.matrix
          id="drivers-matrix"
          rows={Enum.map(Drivers.practices(), fn {k, l, _} -> {k, l} end)}
          columns={Enum.map(Drivers.outcomes(), fn {k, l, _} -> {k, l} end)}
          cells={@cells}
          selected={@selected}
          min={Drivers.min_team_weeks()}
        />
        <GearedWeb.HealthLive.gap id="drivers-mode-gap" signal={:permission_mode} gap={@mode_gap} />
        <p class="mt-3 text-xs text-muted-foreground">
          Spearman correlation with a 95% interval. Weeks of one team are not independent, so the interval is too narrow.
        </p>
      </.card>

      <.card :if={@selected} id="drivers-scatter" title={scatter_title(@selected)}>
        <StatViz.scatter
          id="drivers-points"
          label={scatter_title(@selected)}
          points={points(@cells[@selected], @selected)}
          x_label={practice_label(elem(@selected, 0))}
          y_label={axis_label(elem(@selected, 1))}
          x_format={&tick(practice_kind(elem(@selected, 0)), &1)}
          y_format={&tick(outcome_kind(elem(@selected, 1)), &1)}
        />
        <p class="mt-2 text-xs text-muted-foreground">
          Each dot is one team in one week.
          <span :if={@cells[@selected].status == :ok}>
            rho {StatViz.signed(@cells[@selected].rho)}, 95% interval {StatViz.signed(
              @cells[@selected].low
            )} to {StatViz.signed(@cells[@selected].high)}.
          </span>
        </p>
      </.card>
    </Layouts.app>
    """
  end

  defp scatter_title({p, o}), do: "#{practice_label(p)} and #{outcome_label(o)}"

  defp practice_label(key),
    do: Enum.find_value(Drivers.practices(), fn {k, l, _} -> k == key && l end)

  defp practice_kind(key),
    do: Enum.find_value(Drivers.practices(), fn {k, _, kind} -> k == key && kind end)

  defp outcome_label(key),
    do: Enum.find_value(Drivers.outcomes(), fn {k, l, _} -> k == key && l end)

  defp axis_label(:leverage), do: "Leverage: deliveries per human hour"
  defp axis_label(:cost), do: "Cost: spend per delivery"
  defp axis_label(:slip), do: "Slip: escape rate"

  defp outcome_kind(key),
    do: Enum.find_value(Drivers.outcomes(), fn {k, _, kind} -> k == key && kind end)

  defp points(cell, {p, o}) do
    for {x, y, r} <- cell.points do
      %{
        x: x,
        y: y,
        color: "var(--chart-1)",
        title:
          "#{r.team || "no team"}, #{Calendar.strftime(r.since, "%b %-d")} to #{Calendar.strftime(DateTime.add(r.until, -1), "%b %-d")}: #{format(practice_kind(p), x)}, #{format(outcome_kind(o), y)}"
      }
    end
  end

  defp tick(:ratio, v), do: :erlang.float_to_binary(v * 1.0, decimals: 2)
  defp tick(:usd, v), do: "$#{round(v)}"
  defp tick(kind, v), do: format(kind, v)

  @doc false
  def format(:share, v), do: "#{round(v * 100)}%"
  def format(:number, v), do: :erlang.float_to_binary(v * 1.0, decimals: 1)
  def format(:ratio, v), do: "#{deliveries_per_hour(v)} per h"
  def format(:usd, v), do: "$" <> :erlang.float_to_binary(v * 1.0, decimals: 0)

  def format(:bucket, v) do
    buckets = TeamWeeks.prompt_buckets()
    Enum.at(buckets, v |> round() |> max(0) |> min(length(buckets) - 1))
  end
end
