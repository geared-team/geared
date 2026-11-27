defmodule GearedWeb.SkillsLive do
  @moduledoc "Which skills people install and use, and how sessions with a skill compare."

  use GearedWeb, :live_view

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Privacy, Skills}

  @ranges [{"7d", "7 days", 7}, {"30d", "30 days", 30}, {"90d", "90 days", 90}]
  @grid_rows 12
  # The upper limits of the bins of the adoption grid, and their colors.
  @bins [
    {0.25, "var(--heat-1)"},
    {0.5, "var(--heat-2)"},
    {0.75, "var(--heat-3)"},
    {nil, "var(--heat-4)"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, assign(socket, ranges: @ranges, bins: @bins)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    range = if List.keymember?(@ranges, params["range"], 0), do: params["range"], else: "30d"
    team = if params["team"] in [nil, ""], do: nil, else: params["team"]
    authorize(socket, params, :team, &(&1 |> assign(range: range, team: team) |> load()))
  end

  @impl true
  def handle_info({:ingested, _}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    {_, _, days} = List.keyfind(@ranges, socket.assigns.range, 0)
    now = DateTime.utc_now()

    filters =
      Map.merge(socket.assigns.access, %{since: DateTime.add(now, -days * 86_400), until: now})

    page = Skills.page(filters)
    skills = if page.aggregates, do: page.aggregates.skills, else: []
    shown = Enum.reject(skills, & &1.withheld)

    assign(socket,
      page: page,
      a: page.aggregates,
      shown: shown,
      hidden: length(skills) - length(shown),
      grid: Enum.take(Enum.filter(shown, &(&1.used > 0)), @grid_rows),
      member?: Privacy.visible(filters) != :all,
      teams: Analytics.teams(socket.assigns.current_scope.teams)
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <.page_header eyebrow="Skills">
        Which skills do people use?
        <:subtitle>
          The Geared client sends the names of the installed skills when a session starts. Claude Code reports each run of a skill. This page shows adoption by team, the skills that nobody uses, and how sessions with a skill compare with other sessions of the same teams.
        </:subtitle>
      </.page_header>

      <div class="flex flex-wrap items-center gap-2">
        <.pill_group>
          <.pill
            :for={{key, label, _} <- @ranges}
            id={"range-#{key}"}
            active={key == @range}
            patch={~p"/skills?#{params(key, @team)}"}
          >
            {label}
          </.pill>
        </.pill_group>
        <.pill_group :if={@teams != []}>
          <.pill
            :for={team <- [nil | @teams]}
            id={"team-#{team || "all"}"}
            active={team == @team}
            patch={~p"/skills?#{params(@range, team)}"}
          >
            {team || "All teams"}
          </.pill>
        </.pill_group>
      </div>

      <.card :if={is_nil(@a)} id="skills-withheld" title={Privacy.too_few()}>
        <p class="text-sm">
          This view has a team with fewer than {Privacy.min_group_size()} people in the period. Geared shows no team numbers, because they could point at one person. Choose a larger team.
        </p>
      </.card>

      <%= if @a do %>
        <p id="skills-coverage" class="text-xs text-muted-foreground">
          {@a.reporting} of {@a.active} active people sent a list of installed skills. Only they count as installed.
          <span :if={@a.unnamed > 0} id="skills-unnamed">
            {@a.unnamed} sessions ran a skill without a name. Set OTEL_LOG_TOOL_DETAILS=1 to get the names.
          </span>
        </p>

        <.card id="skills-adoption" title="Adoption by team">
          <.adoption grid={@grid} rows={@a.heatmap} bins={@bins} />
        </.card>

        <div class="grid gap-3 lg:grid-cols-2">
          <.card id="skills-installed" title="Installed and used">
            <.installed skills={@shown} />
          </.card>

          <.card id="skills-lifecycle" title="Lifecycle">
            <.lifecycle skills={@shown} />
          </.card>
        </div>

        <.card id="skills-impact" title="Sessions with the skill against other sessions">
          <.impact rows={Enum.filter(@a.impact, &(&1.sessions > 0))} />
        </.card>

        <p :if={@hidden > 0} id="skills-hidden" class="text-xs text-muted-foreground">
          {@hidden} more skills have fewer than {Privacy.min_group_size()} people. Geared does not show them.
        </p>
      <% end %>

      <.card id="skills-people" title={if @member?, do: "Your skills", else: "Skills of each person"}>
        <.people rows={@page.people} />
      </.card>
    </Layouts.app>
    """
  end

  defp params(range, nil), do: %{range: range}
  defp params(range, team), do: %{range: range, team: team}

  ## Adoption grid

  attr :grid, :list, required: true
  attr :rows, :list, required: true
  attr :bins, :list, required: true

  defp adoption(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table :if={@grid != []} id="adoption-grid" class="w-full text-xs">
        <thead>
          <tr>
            <.th>Skill</.th>
            <.th :for={row <- @rows}>{row.team || "No team"}</.th>
            <.th>Last {Skills.trend_weeks()} weeks</.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={skill <- @grid} class="border-t border-border">
            <td class="py-2 pr-4 font-medium">{skill.name}</td>
            <td :for={row <- @rows} class="py-2 pr-4">
              <.cell row={row} skill={skill.name} bins={@bins} />
            </td>
            <td class="py-2">
              <.sparkline id={"trend-#{skill.name}"} values={skill.trend} />
            </td>
          </tr>
        </tbody>
      </table>
      <.empty :if={@grid == []}>No skill runs in this period.</.empty>
    </div>
    <div
      :if={@grid != []}
      class="mt-3 flex flex-wrap items-center gap-3 text-xs text-muted-foreground"
    >
      <span>Share of the active people of the team who used the skill:</span>
      <span :for={{label, color} <- legend(@bins)} class="inline-flex items-center gap-1">
        <span class="inline-block size-3 rounded-sm" style={"background: #{color}"} />{label}
      </span>
    </div>
    <p class="mt-2 text-xs text-muted-foreground">
      A team with fewer than {Privacy.min_group_size()} people shows no share. The trend line is the share of all active people of the view, for each week.
    </p>
    """
  end

  attr :row, :map, required: true
  attr :skill, :string, required: true
  attr :bins, :list, required: true

  defp cell(%{row: %{withheld: _}} = assigns) do
    ~H"""
    <span class="text-muted-foreground" title={Privacy.too_few()}>–</span>
    """
  end

  defp cell(assigns) do
    share =
      if assigns.row.active > 0,
        do: Map.get(assigns.row.shares, assigns.skill, 0) / assigns.row.active

    assigns = assign(assigns, share: share, color: bin_color(share, assigns.bins))

    ~H"""
    <span
      class="inline-flex items-center gap-1.5 tabular-nums"
      title={"#{Map.get(@row.shares, @skill, 0)} of #{@row.active} people"}
    >
      <span
        class="inline-block size-3.5 rounded-sm"
        style={"background: #{@color || "var(--muted)"}"}
      />
      {if @share, do: "#{round(@share * 100)}%", else: "–"}
    </span>
    """
  end

  defp bin_color(share, _bins) when share in [nil, 0, 0.0], do: nil

  defp bin_color(share, bins) do
    Enum.find_value(bins, fn {limit, color} -> if is_nil(limit) or share < limit, do: color end)
  end

  defp legend(bins) do
    {labels, _} =
      Enum.map_reduce(bins, 0, fn {limit, color}, from ->
        label =
          if limit,
            do: "#{round(from * 100)} to #{round(limit * 100)}%",
            else: "#{round(from * 100)}% or more"

        {{label, color}, limit}
      end)

    [{"none", "var(--muted)"} | labels]
  end

  attr :id, :string, required: true
  attr :values, :list, required: true

  # One line of the weekly shares. A week that the minimum group hides is a
  # gap. The last week has a dot.
  defp sparkline(assigns) do
    {w, h} = {96, 24}
    n = length(assigns.values)
    max = assigns.values |> Enum.reject(&is_nil/1) |> Enum.max(fn -> 0 end) |> max(0.01)
    x = fn i -> 2 + i * (w - 4) / max(n - 1, 1) end
    y = fn v -> h - 3 - v / max * (h - 6) end

    segments =
      assigns.values
      |> Enum.with_index()
      |> Enum.chunk_by(fn {v, _} -> is_nil(v) end)
      |> Enum.reject(fn [{v, _} | _] -> is_nil(v) end)
      |> Enum.map(fn pts -> Enum.map_join(pts, " ", fn {v, i} -> "#{x.(i)},#{y.(v)}" end) end)

    last = List.last(assigns.values)

    assigns =
      assign(assigns,
        w: w,
        h: h,
        segments: segments,
        dot: if(last, do: {x.(n - 1), y.(last)}),
        label:
          Enum.map_join(assigns.values, ", ", &if(&1, do: "#{round(&1 * 100)}%", else: "hidden"))
      )

    ~H"""
    <svg id={@id} width={@w} height={@h} role="img" aria-label={"Weekly share: #{@label}"}>
      <title>Weekly share, oldest first: {@label}</title>
      <polyline
        :for={points <- @segments}
        points={points}
        fill="none"
        stroke="var(--chart-1)"
        stroke-width="2"
        stroke-linejoin="round"
        stroke-linecap="round"
      />
      <circle
        :if={@dot}
        cx={elem(@dot, 0)}
        cy={elem(@dot, 1)}
        r="3"
        fill="var(--chart-1)"
        stroke="var(--card)"
        stroke-width="2"
      />
    </svg>
    """
  end

  ## Installed and used

  attr :skills, :list, required: true

  defp installed(assigns) do
    assigns =
      assign(assigns,
        max:
          assigns.skills
          |> Enum.map(&max(&1.installed, &1.used))
          |> Enum.max(fn -> 1 end)
          |> max(1)
      )

    ~H"""
    <div :if={@skills != []} class="mb-3 flex items-center gap-4 text-xs text-muted-foreground">
      <span class="inline-flex items-center gap-1">
        <span class="inline-block h-2 w-3 rounded-sm" style="background: var(--chart-2)" />Installed
      </span>
      <span class="inline-flex items-center gap-1">
        <span class="inline-block h-2 w-3 rounded-sm" style="background: var(--chart-1)" />Used
      </span>
    </div>
    <ul id="installed-used" class="space-y-3 text-xs">
      <li :for={s <- @skills} id={"installed-#{s.name}"}>
        <div class="flex items-baseline justify-between gap-2">
          <span class="truncate font-medium">{s.name}</span>
          <span class="shrink-0 text-muted-foreground">
            <%= cond do %>
              <% s.installed > 0 and s.used == 0 -> %>
                <span class="rounded bg-warning/15 px-1.5 py-0.5 text-warning">Not used</span>
              <% s.installed == 0 -> %>
                <span title="A plugin, a bundled skill, or a person without a list from the client">
                  Not in a list
                </span>
              <% true -> %>
                {Enum.join(s.scopes, ", ")}
            <% end %>
          </span>
        </div>
        <div class="mt-1 space-y-0.5">
          <.bar value={s.installed} max={@max} color="var(--chart-2)" label="installed" />
          <.bar value={s.used} max={@max} color="var(--chart-1)" label="used" />
        </div>
      </li>
    </ul>
    <.empty :if={@skills == []}>No installed skill and no skill run in this period.</.empty>
    <p class="mt-3 text-xs text-muted-foreground">
      People who have the skill installed, and people who ran it in the period.
    </p>
    """
  end

  attr :value, :integer, required: true
  attr :max, :integer, required: true
  attr :color, :string, required: true
  attr :label, :string, required: true

  defp bar(assigns) do
    ~H"""
    <div class="flex items-center gap-2" title={"#{@value} people #{@label}"}>
      <div class="h-2 flex-1">
        <div
          :if={@value > 0}
          class="h-2 rounded-r"
          style={"width: #{Float.round(@value / @max * 100, 1)}%; background: #{@color}"}
        />
      </div>
      <span class="w-8 text-right tabular-nums text-muted-foreground">{@value}</span>
    </div>
    """
  end

  ## Lifecycle

  attr :skills, :list, required: true

  defp lifecycle(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table :if={@skills != []} id="lifecycle" class="w-full text-xs">
        <thead>
          <tr>
            <.th>Skill</.th>
            <.th>First seen</.th>
            <.th>Peak week</.th>
            <.th>Last used</.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={s <- @skills} class="border-t border-border">
            <td class="py-2 pr-4 font-medium">{s.name}</td>
            <td class="py-2 pr-4 text-muted-foreground">{day(s.first_seen)}</td>
            <td class="py-2 pr-4 tabular-nums">
              {if s.peak_week, do: "#{day(s.peak_week)} (#{s.peak_people} people)", else: "–"}
            </td>
            <td class="py-2 text-muted-foreground">
              {if s.last_used, do: ago(s.last_used), else: "never"}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <.empty :if={@skills == []} />
    <p class="mt-3 text-xs text-muted-foreground">
      From the last {Skills.weeks()} weeks. The peak week has the most people who ran the skill.
    </p>
    """
  end

  defp day(nil), do: "–"
  defp day(time), do: Calendar.strftime(time, "%b %-d")

  ## Impact

  @metrics [
    {:leverage, "Leverage", "Deliveries per human hour. Higher is better."},
    {:cost, "Cost", "Spend per delivery. Lower is better."},
    {:slip, "Slip", "Escape rate. Lower is better."}
  ]

  attr :rows, :list, required: true

  defp impact(assigns) do
    assigns = assign(assigns, metrics: @metrics)

    ~H"""
    <div :if={@rows != []} class="overflow-x-auto">
      <table id="impact" class="w-full min-w-[640px] text-xs">
        <thead>
          <tr>
            <.th>Skill</.th>
            <.th numeric>Sessions</.th>
            <.th :for={{_key, label, hint} <- @metrics}>
              {label}
              <span class="block font-normal normal-case tracking-normal">{hint}</span>
            </.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} class="border-t border-border">
            <td class="py-2 pr-4 font-medium">{row.skill}</td>
            <td class="py-2 pr-4 text-right tabular-nums">{row.sessions} / {row.comparable}</td>
            <td :for={{key, _label, _hint} <- @metrics} class="py-2 pr-4">
              <.dot id={"impact-#{row.skill}-#{key}"} metric={key} value={Map.get(row, key)} />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <.empty :if={@rows == []}>No skill runs in this period.</.empty>
    <p class="mt-3 text-xs text-muted-foreground">
      Each dot is the difference from interactive Claude Code sessions of the same teams without the skill, with a 90% band. The middle line is no difference. Leverage and Cost show the difference in percent, Slip in percentage points. A metric needs {Skills.min_sessions()} sessions and {Skills.min_deliveries()} deliveries on each side. Sessions with a skill can have other tasks, so a difference is not a cause.
    </p>
    """
  end

  attr :id, :string, required: true
  attr :metric, :atom, required: true
  attr :value, :map, default: nil

  defp dot(%{value: nil} = assigns) do
    ~H"""
    <span id={@id} class="text-muted-foreground">Too few sessions</span>
    """
  end

  defp dot(assigns) do
    {w, h} = {160, 18}
    v = assigns.value
    # Percent for the two ratios, percentage points for the escape rate.
    scale = if assigns.metric == :slip, do: 0.25, else: 1.0
    clamp = fn x -> x |> max(-scale) |> min(scale) end
    x = fn d -> w / 2 + clamp.(d) / scale * (w / 2 - 6) end
    unit = if assigns.metric == :slip, do: " points", else: "%"
    fmt = fn d -> "#{if d > 0, do: "+"}#{round(d * 100)}#{unit}" end

    assigns =
      assign(assigns,
        w: w,
        h: h,
        cx: x.(v.difference),
        x1: x.(v.low),
        x2: x.(v.high),
        label: fmt.(v.difference),
        band: "#{fmt.(v.low)} to #{fmt.(v.high)}"
      )

    ~H"""
    <span id={@id} class="inline-flex items-center gap-2">
      <svg width={@w} height={@h} role="img" aria-label={"#{@label}, band #{@band}"}>
        <title>{@label}, 90% band {@band}</title>
        <line x1={@w / 2} x2={@w / 2} y1="1" y2={@h - 1} stroke="var(--border)" stroke-width="1" />
        <line
          x1={@x1}
          x2={@x2}
          y1={@h / 2}
          y2={@h / 2}
          stroke="var(--chart-1)"
          stroke-opacity="0.3"
          stroke-width="6"
          stroke-linecap="round"
        />
        <circle
          cx={@cx}
          cy={@h / 2}
          r="4"
          fill="var(--chart-1)"
          stroke="var(--card)"
          stroke-width="2"
        />
      </svg>
      <span class="w-16 tabular-nums">{@label}</span>
    </span>
    """
  end

  ## People

  attr :rows, :list, required: true

  defp people(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table :if={@rows != []} id="skills-people-table" class="w-full text-xs">
        <thead>
          <tr>
            <.th>Person</.th>
            <.th numeric>Installed</.th>
            <.th>Used (sessions)</.th>
            <.th>Installed, not used</.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} id={"person-#{row.person}"} class="border-t border-border">
            <td class="py-2 pr-4">{row.person}</td>
            <td class="py-2 pr-4 text-right tabular-nums">{length(row.installed)}</td>
            <td class="py-2 pr-4">
              {Enum.map_join(row.used, ", ", fn {skill, n} -> "#{skill} (#{n})" end)}
            </td>
            <td class="py-2 text-muted-foreground">{Enum.join(row.unused, ", ")}</td>
          </tr>
        </tbody>
      </table>
    </div>
    <.empty :if={@rows == []}>No installed skill and no skill run in this period.</.empty>
    """
  end
end
