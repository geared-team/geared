defmodule GearedWeb.DriversLive do
  @moduledoc """
  Which practices go with better outcomes: the sessions with and without
  each practice (`Geared.Analytics.SessionDrivers`), and the rank
  correlation over the team weeks (`Geared.Analytics.Drivers`) for Leverage,
  Cost and Slip. Only admins and leads can open it (`GearedWeb.UserAuth`),
  as for the team views of the people page.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "90d"}

  alias Geared.Analytics.{Drivers, SessionDrivers, TeamWeeks}
  alias GearedWeb.{Metrics, StatViz}

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    # The whole team weeks inside the window, and the sessions of the
    # window, at the same time.
    range = socket.assigns.range
    filters = DateRange.filters(range, socket.assigns.access)
    weeks = max(round(DateRange.days(range) / 7), 1)
    sessions = Task.async(fn -> SessionDrivers.table(filters) end)
    rows = Drivers.team_weeks(socket.assigns.access, weeks, filters.until)
    comparison = Task.await(sessions, :infinity)
    plan = Enum.find(comparison, &(&1.key == :plan))
    gap? = plan.known == 0 or Enum.all?(rows, &is_nil(&1.plan_share))

    assign(socket,
      weeks: weeks,
      team_weeks: length(rows),
      cells: Drivers.matrix(rows),
      comparison: comparison,
      selected: nil,
      synced: GearedWeb.Freshness.pull_requests()
    )
    # The gap line loads after the cards, so it does not hold the page.
    |> assign_async(:mode_gap, fn ->
      {:ok, %{mode_gap: if(gap?, do: Geared.Analytics.Health.gap(filters, :permission_mode))}}
    end)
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
          The sessions with and without each practice, and the rank correlation of each practice with Leverage, Cost and Slip over the weeks of each team.
        </:subtitle>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <GearedWeb.Freshness.pull_requests_line id="pull-requests-synced" data={@synced} />

      <.card id="session-drivers" title="Sessions with and without each practice">
        <div class="mb-3 flex flex-wrap items-center gap-2">
          <span
            id="sessions-not-proof"
            class="rounded-md bg-warning/15 px-2 py-0.5 text-xs font-semibold text-warning"
          >
            Correlation, not a cause
          </span>
          <span class="text-xs text-muted-foreground">
            Interactive sessions of all agents inside the filters.
          </span>
        </div>
        <p id="work-type-rule" class="mb-3 text-sm text-muted-foreground">
          The sessions without a practice count with the work type mix of the sessions with it, so the task mix does not decide the answer.
        </p>
        <.comparison rows={@comparison} />
        <GearedWeb.HealthLive.gap
          :if={Enum.find(@comparison, &(&1.key == :plan)).known == 0}
          id="sessions-mode-gap"
          signal={:permission_mode}
          gap={@mode_gap.result}
        />
        <p class="mt-3 text-xs text-muted-foreground">
          An effect needs {SessionDrivers.min_sessions()} sessions and {SessionDrivers.min_deliveries()} deliveries on each side. Its color shows only when the 95% interval excludes 0. A prompt band is the median prompt length of a session, and it compares with the sessions of the other two bands. People choose a practice for some tasks and not for others, so this is a correlation, not a cause.
        </p>
      </.card>

      <.card id="drivers" title="Team weeks: practices against outcomes">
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
        <GearedWeb.HealthLive.gap
          id="drivers-mode-gap"
          signal={:permission_mode}
          gap={@mode_gap.result}
        />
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

  attr :rows, :list, required: true

  defp comparison(assigns) do
    assigns = assign(assigns, metrics: SessionDrivers.metrics())

    ~H"""
    <div class="overflow-x-auto">
      <table id="session-comparison" class="w-full min-w-[880px] text-xs">
        <thead>
          <tr>
            <.th>Practice</.th>
            <.th :for={metric <- @metrics}>
              {Metrics.name(metric)}
              <span class="block font-normal normal-case tracking-normal">
                {Metrics.short(metric)}
              </span>
            </.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"practice-#{row.key}"} class="border-t border-border align-top">
            <td class="w-56 py-3 pr-4">
              <div class="font-medium">{row.label}</div>
              <div :if={band(row.key)} class="text-muted-foreground">{band(row.key)}</div>
              <div :if={row.known > 0} class="mt-1 space-y-0.5 text-muted-foreground tabular-nums">
                <div>
                  With: {count(row.with.sessions, "session")}, {count(row.with.deliveries, "delivery")}
                </div>
                <div>
                  Without: {count(row.without.sessions, "session")}, {count(
                    row.without.deliveries,
                    "delivery"
                  )}
                </div>
                <div :if={row.dropped > 0} id={"dropped-#{row.key}"}>
                  {count(row.dropped, "session")} left out: no session of their work type on the other side.
                </div>
              </div>
              <span
                :if={row.known > 0 and row.gate != :ok}
                id={"gate-#{row.key}"}
                class="mt-1.5 inline-block rounded-md bg-muted px-1.5 py-0.5 text-[11px] text-muted-foreground"
              >
                {gate_text(row.gate)}
              </span>
            </td>
            <td
              :if={row.known == 0}
              id={"not-collected-#{row.key}"}
              colspan={length(@metrics)}
              class="py-3 text-muted-foreground"
            >
              Not collected: no session in this range sends this signal.
            </td>
            <td
              :for={metric <- @metrics}
              :if={row.known > 0}
              id={"cell-#{row.key}-#{metric}"}
              class="py-3 pr-4"
            >
              <.side label="With" metric={metric} side={row.with} />
              <.side label="Without" metric={metric} side={row.without} />
              <.effect id={"effect-#{row.key}-#{metric}"} row={row} metric={metric} />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :metric, :atom, required: true
  attr :side, :map, required: true

  defp side(assigns) do
    value = assigns.side.values[assigns.metric]
    base = Metrics.get(assigns.metric).count
    n = Map.fetch!(assigns.side, base)

    assigns =
      assign(assigns,
        value: value,
        low: value != nil and n < Metrics.low_confidence_events(),
        n: n,
        unit: Atom.to_string(base)
      )

    ~H"""
    <div class="flex flex-wrap items-baseline gap-x-1.5 tabular-nums">
      <span class="w-14 text-muted-foreground">{@label}</span>
      <span class="font-medium">{Metrics.format(@metric, @value)}</span>
      <.low_confidence :if={@low} n={@n} unit={@unit} />
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :metric, :atom, required: true

  # The difference with its interval, only when the gate passes. The
  # change is gray "within noise" when the interval includes 0.
  defp effect(assigns) do
    %{row: row, metric: metric} = assigns
    effect = row.effects[metric]

    change =
      effect &&
        Metrics.change(metric, row.with.values[metric], row.without.values[metric],
          interval: {effect.low, effect.high}
        )

    assigns = assign(assigns, change: change, effect: effect)

    ~H"""
    <div :if={@change} class="mt-1 flex flex-wrap items-center gap-1">
      <.change id={@id} change={@change} title="Difference from the sessions without the practice" />
      <span class="text-[11px] text-muted-foreground tabular-nums">
        95%: {Metrics.interval_text(@metric, {@effect.low, @effect.high})}
      </span>
    </div>
    """
  end

  defp band(:short_prompts), do: "Median prompt under 100 characters"
  defp band(:medium_prompts), do: "Median prompt of 100 to 499 characters"
  defp band(:long_prompts), do: "Median prompt of 500 characters or more"
  defp band(_practice), do: nil

  defp count(1, unit), do: "1 #{unit}"
  defp count(n, "delivery"), do: "#{n} deliveries"
  defp count(n, unit), do: "#{n} #{unit}s"

  defp gate_text({kind, n, side}) do
    unit =
      case {kind, n} do
        {:sessions, 1} -> "session"
        {:sessions, _} -> "sessions"
        {:deliveries, 1} -> "delivery"
        {:deliveries, _} -> "deliveries"
      end

    "Needs #{n} more #{unit} #{side} the practice"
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
