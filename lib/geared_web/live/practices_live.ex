defmodule GearedWeb.PracticesLive do
  @moduledoc """
  Which ways of working go with more delivered changes or a lower cost? The page follows the page anatomy of
  `docs/archive/vision.md`:

  1. The question, as the title.
  2. The answer in plain words (`answer/1`) with the clearest difference
     of all comparisons and metrics, "How sure is this?" with its interval
     (`how_sure/1`), and one freshness line.
  3. Breakdown: the difference of each comparison from the sessions
     without it, sorted, with its 95% interval as a range.
  4. Findings: the differences whose interval excludes 0.
  5. Rows: one table of the comparisons with all metrics.

  A comparison is a practice, a skill or an MCP server that sessions used
  (`Geared.Analytics.SessionDrivers`). All comparisons share one gate
  (#{30} sessions and #{10} deliveries on each side) and one interval
  (95%).

  Only admins and leads can open the page (`GearedWeb.UserAuth`), as for
  the drivers page before it.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "90d"}

  alias Geared.Analytics
  alias Geared.Analytics.SessionDrivers
  alias GearedWeb.{Metrics, Table}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, metric: hd(SessionDrivers.metrics()))}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load/1)
  end

  defp load(socket) do
    filters = DateRange.filters(socket.assigns.range, socket.assigns.access)

    data =
      Analytics.concurrently(%{
        comparison: fn -> SessionDrivers.table(filters) end,
        synced: fn -> GearedWeb.Freshness.pull_requests() end
      })

    mode_gap? = Enum.find(data.comparison, &(&1.key == :plan)).known == 0
    findings = findings(data.comparison)

    socket
    |> assign(
      comparison: data.comparison,
      synced: data.synced,
      mode_gap?: mode_gap?,
      findings: findings,
      answer: answer(data.comparison, findings),
      evidence: evidence(findings)
    )
    # The gap line loads after the cards, so it does not hold the page.
    |> assign_async(
      :mode_gap,
      Geared.Tenant.wrap(fn ->
        {:ok,
         %{mode_gap: if(mode_gap?, do: Geared.Analytics.Health.gap(filters, :permission_mode))}}
      end)
    )
  end

  @impl true
  def handle_event("metric", %{"metric" => name}, socket) do
    metric = Enum.find(SessionDrivers.metrics(), socket.assigns.metric, &(to_string(&1) == name))
    {:noreply, assign(socket, metric: metric)}
  end

  ## The answer and the findings

  @doc """
  The clearest comparison, with its evidence in `how_sure/1`.
  """
  def answer(rows), do: answer(rows, findings(rows))

  defp answer(_rows, [first | _]), do: first.text

  defp answer(rows, []) do
    case Enum.count(rows, &(&1.gate == :ok)) do
      0 ->
        "Too few sessions to compare practices."

      n ->
        "No clear difference yet. " <>
          "#{n} of #{length(rows)} #{if n == 1, do: "has", else: "have"} enough sessions."
    end
  end

  @doc """
  The words behind "How sure is this?" under the answer: the 95% interval
  of the clearest difference, and the rule for a clear difference.
  """
  def how_sure(rows), do: evidence(findings(rows))

  defp evidence(findings) do
    rule =
      "Each group needs #{SessionDrivers.min_sessions()} sessions and #{SessionDrivers.min_deliveries()} merged PRs. " <>
        "The 95% interval must exclude zero."

    case findings do
      [%{row: row, metric: metric, effect: effect} | _] ->
        base = Metrics.get(metric).count

        [
          "#{count(Map.fetch!(row.with, base), unit(base))} in the first group and #{count(Map.fetch!(row.without, base), unit(base))} in the comparison group.",
          "95% interval for the difference: #{Metrics.interval_text(metric, {effect.low, effect.high})}.",
          rule
        ]

      [] ->
        [rule]
    end
  end

  @words %{
    delivery_rate: {"deliver more often", "deliver less often"},
    cost_per_change: {"have a higher token cost per merge", "have a lower token cost per merge"}
  }

  @doc """
  The differences of the comparisons in each metric whose 95% interval
  excludes 0, the clearest first: the largest distance of the interval
  from 0 for its width. The text says the difference in plain words.
  """
  def findings(rows) do
    for metric <- SessionDrivers.metrics(),
        row <- rows,
        effect = row.effects[metric],
        effect != nil and effect.high > effect.low,
        effect.low > 0 or effect.high < 0 do
      %{
        id: "finding-#{row.key}-#{metric}",
        row: row,
        metric: metric,
        effect: effect,
        score: abs(effect.low + effect.high) / (effect.high - effect.low),
        change: change(row, metric),
        text: comparison_text(row, metric, effect.low > 0)
      }
    end
    |> Enum.sort_by(&(-&1.score))
  end

  defp comparison_text(row, :human_time_per_delivery = metric, _) do
    "#{sessions_of(row)} averaged #{Metrics.format(metric, row.with.values[metric])} of human time per merged PR. Other sessions averaged #{Metrics.format(metric, row.without.values[metric])}."
  end

  defp comparison_text(row, metric, higher?) do
    {more, less} = Map.fetch!(@words, metric)

    "#{sessions_of(row)} #{if higher?, do: more, else: less}: #{Metrics.format(metric, row.with.values[metric])} against #{Metrics.format(metric, row.without.values[metric])}."
  end

  defp sessions_of(%{kind: :skill, label: label}), do: "Sessions that ran the skill “#{label}”"

  defp sessions_of(%{kind: :mcp, label: label}),
    do: "Sessions that used the MCP server “#{label}”"

  defp sessions_of(%{key: :plan}), do: "Sessions in plan mode"
  defp sessions_of(%{key: :parallel}), do: "Parallel sessions"
  defp sessions_of(%{key: :mcp}), do: "Sessions that called an MCP server"
  defp sessions_of(%{label: label}), do: "Sessions with #{String.downcase(label)}"

  defp change(row, metric) do
    effect = row.effects[metric]

    effect &&
      Metrics.change(metric, row.with.values[metric], row.without.values[metric],
        interval: {effect.low, effect.high}
      )
  end

  defp unit(:sessions), do: "session"
  defp unit(:deliveries), do: "merged PR"

  defp count(1, unit), do: "1 #{unit}"
  defp count(n, unit), do: "#{n} #{unit}s"

  ## Export

  @doc "The columns of the comparison table and of its CSV export."
  def columns do
    side = fn label, side, key ->
      %{key: nil, label: label, numeric: true, csv: &Map.fetch!(Map.fetch!(&1, side), key)}
    end

    [
      %{key: nil, label: "Comparison", numeric: false, csv: & &1.label},
      %{key: nil, label: "Kind", numeric: false, csv: &kind/1},
      side.("Sessions with", :with, :sessions),
      side.("Deliveries with", :with, :deliveries),
      side.("Sessions without", :without, :sessions),
      side.("Deliveries without", :without, :deliveries),
      %{key: nil, label: "Enough data", numeric: false, csv: &(&1.gate == :ok)}
    ] ++
      Enum.flat_map(SessionDrivers.metrics(), fn m ->
        name = Metrics.name(m)
        effect = fn key -> &(&1.effects[m] && Map.fetch!(&1.effects[m], key)) end

        [
          %{key: nil, label: "#{name} with", numeric: true, csv: & &1.with.values[m]},
          %{key: nil, label: "#{name} without", numeric: true, csv: & &1.without.values[m]},
          %{key: nil, label: "#{name} difference", numeric: true, csv: effect.(:difference)},
          %{key: nil, label: "#{name} 95% low", numeric: true, csv: effect.(:low)},
          %{key: nil, label: "#{name} 95% high", numeric: true, csv: effect.(:high)}
        ]
      end)
  end

  @doc """
  All rows of the comparison table, for the CSV export. Only admins and
  leads get them.
  """
  def export(range, %{visible: :all} = access, _params) do
    filters = DateRange.filters(range, access)
    {:ok, "practices", columns(), SessionDrivers.table(filters)}
  end

  def export(_range, _access, _params), do: :error

  defp kind(%{kind: :skill}), do: "skill"
  defp kind(%{kind: :mcp}), do: "MCP server"
  defp kind(_row), do: "practice"

  ## Render

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Practices
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="answers" class="space-y-3">
        <p
          id="answer-text"
          class="text-base font-medium leading-snug"
        >
          <GearedWeb.PageAnswer.no_data_since range={@range} />
          {@answer}
        </p>
        <.how id="how-sure" summary="How sure is this?" class="">
          <p :for={line <- @evidence}>{line}</p>
        </.how>
        <div
          id="freshness"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
        >
          <GearedWeb.Freshness.pull_requests_line id="pull-requests-synced" data={@synced} />
        </div>
      </section>

      <.card id="session-drivers" title="Comparison by practice">
        <div class="mb-4 flex flex-wrap items-center justify-between gap-3">
          <.pill_group>
            <button
              :for={m <- SessionDrivers.metrics()}
              id={"metric-#{m}"}
              type="button"
              phx-click="metric"
              phx-value-metric={m}
              aria-pressed={to_string(@metric == m)}
              class={pill_class()}
            >
              {Metrics.name(m)}
            </button>
          </.pill_group>
          <span
            id="sessions-not-proof"
            class="rounded-md bg-warning/15 px-2 py-0.5 text-xs font-semibold text-warning"
          >
            This comparison cannot show cause.
          </span>
        </div>
        <.differences id="differences" rows={@comparison} metric={@metric} />
        <GearedWeb.HealthLive.gap
          :if={@mode_gap?}
          id="sessions-mode-gap"
          signal={:permission_mode}
          gap={@mode_gap.result}
        />
        <.how id="work-type-rule">
          <p>MCP comparisons include only sessions with the server installed.</p>
          <p>
            Geared compares interactive sessions and adjusts for the work type mix. People choose which practices to use, so task differences can still affect the results.
          </p>
        </.how>
      </.card>

      <.card :if={@findings != []} id="findings" title="Findings">
        <ul class="divide-y divide-border">
          <li :for={f <- @findings} id={f.id} class="flex flex-wrap items-center gap-2 py-2.5 text-sm">
            <span class="min-w-0 flex-1">{f.text}</span>
            <.change change={f.change} title="Comparison by practice" />
            <.link
              :if={sessions_dims(f.row)}
              navigate={Filters.path(@range, @access, "/sessions", sessions_dims(f.row))}
              class="text-xs font-semibold text-muted-foreground hover:text-accent-ink"
            >
              See sessions
            </.link>
          </li>
        </ul>
      </.card>

      <.card id="practice-rows" title="All comparisons">
        <div class="mb-3">
          <Table.tools
            for="session-comparison"
            export="practices"
            range={@range}
            total={length(@comparison)}
          />
        </div>
        <.comparison rows={@comparison} range={@range} access={@access} />
      </.card>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :metric, :atom, required: true

  # The difference of each comparison in `metric`, sorted from the best to
  # the worst, with its interval as a range around 0. The comparisons
  # without a difference follow, with what they need.
  defp differences(assigns) do
    %{rows: rows, metric: metric} = assigns
    sign = if Metrics.get(metric).direction == :down, do: -1, else: 1
    {shown, waiting} = Enum.split_with(rows, &(&1.effects[metric] != nil))
    {waiting_skills, waiting} = Enum.split_with(waiting, &(&1.kind in [:skill, :mcp]))
    shown = Enum.sort_by(shown, &(-sign * &1.effects[metric].difference))

    reach =
      shown
      |> Enum.flat_map(&[abs(&1.effects[metric].low), abs(&1.effects[metric].high)])
      |> Enum.max(fn -> 0.0 end)
      |> max(0.01)

    assigns =
      assign(assigns,
        shown: shown,
        waiting: waiting,
        waiting_skills: waiting_skills,
        reach: reach,
        rate: Metrics.get(metric).rate
      )

    ~H"""
    <div id={@id} class="@container space-y-1 [overflow-wrap:anywhere]">
      <div
        :if={@shown != []}
        class="grid @2xl:grid-cols-[14rem_1fr_12rem] gap-x-4 text-xs text-muted-foreground"
      >
        <span class="hidden @2xl:block" />
        <div class="grid grid-cols-3 tabular-nums">
          <span>{axis(-@reach, @rate)}</span>
          <span class="text-center">0</span>
          <span class="text-right">{axis(@reach, @rate)}</span>
        </div>
        <span class="hidden @2xl:block" />
      </div>
      <div
        :for={row <- @shown}
        id={"difference-#{row.key}"}
        class="grid @2xl:grid-cols-[14rem_1fr_12rem] items-center gap-x-4 border-t border-border py-2 text-sm"
      >
        <span class="@2xl:truncate" title={row.label}>{row.label}</span>
        <.range_bar
          point={row.effects[@metric].difference}
          low={row.effects[@metric].low}
          high={row.effects[@metric].high}
          reach={@reach}
          verdict={change(row, @metric).verdict}
        />
        <span class="flex flex-wrap items-center gap-x-2 gap-y-1 text-xs tabular-nums @2xl:block">
          <.change
            class="whitespace-normal!"
            id={"effect-#{row.key}-#{@metric}"}
            change={change(row, @metric)}
            title="Comparison by practice"
          />
          <span class="mt-0.5 block text-xs text-muted-foreground">
            95%: {Metrics.interval_text(
              @metric,
              {row.effects[@metric].low, row.effects[@metric].high}
            )}
          </span>
        </span>
      </div>
      <div
        :for={row <- @waiting}
        id={"difference-#{row.key}"}
        class="grid items-center @2xl:grid-cols-[14rem_1fr] gap-x-4 border-t border-border py-2 text-sm"
      >
        <span class="text-muted-foreground @2xl:truncate" title={row.label}>{row.label}</span>
        <span class="text-xs text-muted-foreground">{waiting_text(row)}</span>
      </div>
      <div :if={@waiting_skills != []} id="waiting-skills" class="border-t border-border py-2">
        <.how
          summary={"#{waiting_summary(@waiting_skills)} without enough data"}
          class=""
        >
          <p :for={row <- @waiting_skills} id={"difference-#{row.key}"}>
            {row.label}: {waiting_text(row)}
          </p>
        </.how>
      </div>
    </div>
    """
  end

  defp waiting_summary(rows) do
    [skill: "skill", mcp: "MCP server"]
    |> Enum.map(fn {kind, unit} -> {Enum.count(rows, &(&1.kind == kind)), unit} end)
    |> Enum.reject(&(elem(&1, 0) == 0))
    |> Enum.map_join(" and ", fn {n, unit} -> count(n, unit) end)
  end

  defp waiting_text(%{known: 0}), do: "Not collected: no session in this range sends this signal."
  defp waiting_text(%{gate: :ok}), do: "No difference: a side has no value."
  defp waiting_text(%{gate: gate}), do: gate_text(gate)

  defp axis(v, true), do: "#{if v < 0, do: "−", else: "+"}#{round(abs(v) * 100)} pts"
  defp axis(v, false), do: "#{if v < 0, do: "−", else: "+"}#{round(abs(v) * 100)}%"

  attr :point, :float, required: true
  attr :low, :float, required: true
  attr :high, :float, required: true
  attr :reach, :float, required: true
  attr :verdict, :atom, required: true

  # A value and its interval on an axis from -reach to +reach, with 0 in
  # the middle.
  defp range_bar(assigns) do
    x = fn v -> (50 + v / assigns.reach * 50) |> max(0) |> min(100) end

    assigns =
      assign(assigns,
        left: x.(assigns.low),
        width: max(x.(assigns.high) - x.(assigns.low), 0.5),
        at: x.(assigns.point)
      )

    ~H"""
    <div class="relative h-5 w-full">
      <div class="absolute inset-y-0 left-1/2 w-px bg-border" />
      <div
        class={["absolute top-1/2 h-1.5 -translate-y-1/2 rounded-full", range_class(@verdict)]}
        style={"left: #{@left}%; width: #{@width}%"}
      />
      <div
        class={[
          "absolute top-1/2 size-3 -translate-x-1/2 -translate-y-1/2 rounded-full ring-2 ring-card",
          dot_class(@verdict)
        ]}
        style={"left: #{@at}%"}
      />
    </div>
    """
  end

  defp range_class(:better), do: "bg-success/35"
  defp range_class(:worse), do: "bg-destructive/35"
  defp range_class(_verdict), do: "bg-muted-foreground/25"

  defp dot_class(:better), do: "bg-success"
  defp dot_class(:worse), do: "bg-destructive"
  defp dot_class(_verdict), do: "bg-muted-foreground"

  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true

  defp comparison(assigns) do
    assigns = assign(assigns, metrics: SessionDrivers.metrics())

    ~H"""
    <div class="overflow-x-auto">
      <table id="session-comparison" class="w-full min-w-[880px] text-xs">
        <thead>
          <tr>
            <.th>Practice, skill or MCP server</.th>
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
              <div class="text-muted-foreground">{detail(row)}</div>
              <.link
                :if={row.kind in [:skill, :mcp]}
                id={"sessions-#{row.key}"}
                navigate={Filters.path(@range, @access, "/sessions", sessions_dims(row))}
                class="text-accent-ink hover:underline"
              >
                See sessions
              </.link>
              <div :if={row.known > 0} class="mt-1 space-y-0.5 text-muted-foreground tabular-nums">
                <div>
                  With: {count(row.with.sessions, "session")}, {count(
                    row.with.deliveries,
                    "change"
                  )}
                </div>
                <div>
                  Without: {count(row.without.sessions, "session")}, {count(
                    row.without.deliveries,
                    "change"
                  )}
                </div>
                <div :if={row.dropped > 0} id={"dropped-#{row.key}"}>
                  {count(row.dropped, "session")} left out: no session of their work type on the other side.
                </div>
              </div>
              <span
                :if={row.known > 0 and row.gate != :ok}
                id={"gate-#{row.key}"}
                class="mt-1.5 inline-block rounded-md bg-muted px-1.5 py-0.5 text-xs text-muted-foreground"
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
              <div :if={change(row, metric)} class="mt-1">
                <.change change={change(row, metric)} title="Comparison by practice" />
              </div>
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
        low: value != nil and Metrics.low_confidence?(n),
        n: n,
        unit: if(base == :deliveries, do: "changes", else: Atom.to_string(base))
      )

    ~H"""
    <div class="flex flex-wrap items-baseline gap-x-1.5 tabular-nums">
      <span class="w-14 text-muted-foreground">{@label}</span>
      <span class="font-medium">{Metrics.format(@metric, @value)}</span>
      <.low_confidence :if={@low} n={@n} unit={@unit} />
    </div>
    """
  end

  # The sessions list of a skill comparison.
  defp sessions_dims(%{kind: :skill, label: label}), do: [skill: label]
  defp sessions_dims(%{kind: :mcp, label: label}), do: [mcp_server: label]
  defp sessions_dims(_row), do: nil

  defp detail(%{kind: :skill}), do: "Sessions that ran this skill"

  defp detail(%{kind: :mcp}),
    do:
      "MCP server: sessions that used it, against sessions that have it installed and did not use it"

  defp detail(%{key: :short_prompts}), do: "Median prompt under 100 characters"
  defp detail(%{key: :medium_prompts}), do: "Median prompt of 100 to 499 characters"
  defp detail(%{key: :long_prompts}), do: "Median prompt of 500 characters or more"
  defp detail(_row), do: nil

  defp gate_text({kind, n, side}) do
    unit =
      case {kind, n} do
        {:sessions, 1} -> "session"
        {:sessions, _} -> "sessions"
        {:deliveries, 1} -> "delivered change"
        {:deliveries, _} -> "delivered changes"
      end

    "Needs #{n} more #{unit} #{side} it"
  end
end
