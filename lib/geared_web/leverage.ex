defmodule GearedWeb.Leverage do
  @moduledoc """
  The leverage report: the three answers, the leverage map, the cost flow,
  human attention, work types and trim findings. The home page shows it for
  everyone or one team, and the person page shows it for one person, from
  the same functions, so the two never disagree.
  """

  use GearedWeb, :html

  alias Geared.Analytics
  alias GearedWeb.{Answers, CostViz, Viz}

  @doc """
  The data of the report for the filters. `period` is
  `Geared.Analytics.period/1`. The links to other pages carry `range_query`,
  the window of the page (`GearedWeb.DateRange.query/1`).
  """
  def report_data(filters, period \\ nil, range_query \\ %{}) do
    period = period || Analytics.period(filters)
    data(filters, period, range_query)
  end

  # The total of the period would point at a small team
  # (`Geared.Analytics.Privacy`), so only the leverage map shows, without
  # the small teams.
  defp data(filters, %{overview: %{withheld: true}} = period, _range_query),
    do: %{withheld: true, trails: trails(filters, period.human)}

  defp data(filters, period, range_query) do
    %{
      withheld: false,
      answers: Answers.answers(period.overview.total, period.previous, period.context),
      findings:
        filters |> Analytics.findings(period.overview) |> Enum.map(&with_range(&1, range_query)),
      trails: trails(filters, period.human),
      attention: Analytics.attention(filters),
      work_types: Analytics.work_types(filters),
      modes: Analytics.mode_split(filters, period.overview.total),
      cost: cost_data(filters, range_query)
    }
  end

  # The link of a finding opens the same window as the page.
  defp with_range(%{savings: %{link: link} = savings} = finding, range_query)
       when range_query != %{} do
    uri = URI.parse(link)

    query =
      uri.query |> URI.decode_query() |> Map.drop(~w(range from to)) |> Map.merge(range_query)

    %{
      finding
      | savings: %{savings | link: URI.to_string(%{uri | query: URI.encode_query(query)})}
    }
  end

  defp with_range(finding, _range_query), do: finding

  # The cost flow at its finest grain, and the link of each waste node to
  # the list of its sessions, for the same window and filters.
  defp cost_data(filters, range_query) do
    rows = Analytics.CostFlow.rows(filters)

    team =
      case filters.teams do
        [one] -> one
        _ -> nil
      end

    query = Map.merge(range_query, %{team: team, person: filters[:person]})

    %{
      rows: rows,
      team_rows: Analytics.CostFlow.team_rows(rows, filters),
      total: Enum.sum_by(rows, & &1.cost),
      waste: Analytics.CostFlow.waste(rows),
      href: fn kind ->
        ~p"/waste?#{query |> Map.put(:kind, kind) |> Map.reject(fn {_, v} -> is_nil(v) end)}"
      end
    }
  end

  # For one person, the map shows one trail with the person's name.
  defp trails(%{person: person} = filters, human) when is_binary(person) do
    points = filters |> Analytics.leverage_trail(human) |> Map.values() |> List.flatten()
    if points == [], do: %{}, else: %{(person |> String.split("@") |> hd()) => points}
  end

  defp trails(filters, human), do: Analytics.leverage_trail(filters, human)

  attr :report, :map, required: true

  def report(%{report: %{withheld: true}} = assigns) do
    ~H"""
    <.card id="withheld" title={Geared.Analytics.Privacy.too_few()}>
      <p class="text-sm">
        This view has a team with fewer than {Geared.Analytics.Privacy.min_group_size()} people in the period. Geared shows no total, because the total could give the numbers of that team. Choose a larger team or a longer period.
      </p>
    </.card>
    <.card id="leverage" title="Leverage map: last 4 weeks">
      <div class="mx-auto max-w-3xl">
        <Viz.leverage_map id="leverage-map" trails={@report.trails} />
      </div>
      <p class="mt-2 text-xs text-muted-foreground">
        Each dot is a team in one week. A team with fewer than {Geared.Analytics.Privacy.min_group_size()} people in a week has no dot.
      </p>
    </.card>
    """
  end

  def report(assigns) do
    ~H"""
    <section id="answers" class="grid gap-3 lg:grid-cols-3">
      <.answer
        id="ratio"
        label="Leverage"
        question="How much do agents deliver per hour of human attention?"
        answer={@report.answers.ratio}
      />
      <.answer
        id="friction"
        label="Cost"
        question="What does each delivered change cost?"
        answer={@report.answers.friction}
      />
      <.answer
        id="slip"
        label="Slip"
        question="Does what the agents deliver last?"
        answer={@report.answers.slip}
      />
    </section>

    <.card id="modes" title="Interactive and autonomous sessions">
      <div class="space-y-3">
        <.mode_bar
          :for={
            {label, key, format} <- [
              {"Sessions", :sessions, &Integer.to_string/1},
              {"Spend", :spend, &usd/1},
              {"Deliveries", :deliveries, &Integer.to_string/1}
            ]
          }
          id={"modes-#{key}"}
          label={label}
          interactive={@report.modes.interactive[key]}
          autonomous={@report.modes.autonomous[key]}
          format={format}
        />
      </div>
      <p class="mt-3 text-xs text-muted-foreground">
        <span class="mr-1 inline-block size-2.5 rounded-sm bg-accent-ink" />Interactive: a person works in the session.
        <span class="ml-3 mr-1 inline-block size-2.5 rounded-sm bg-muted-foreground/50" />Autonomous: the agent runs alone, for example <code>claude -p</code>,
        <code>codex exec</code>
        or a CI job.
        Leverage counts only the deliveries of interactive sessions: merged pull requests and direct pushes. Geared calls a session autonomous only when the agent says so and no person acted in it.
      </p>
    </.card>

    <.card id="leverage" title="Leverage map: last 4 weeks">
      <div class="mx-auto max-w-3xl">
        <Viz.leverage_map id="leverage-map" trails={@report.trails} />
      </div>
      <p class="mt-2 text-xs text-muted-foreground">
        Each dot is a team in one week: human hours across, deliveries of interactive sessions up (merged pull requests and direct pushes). The rays are ratios: a team on a steeper ray gets more changes from each hour. The largest dot is this week. A team with fewer than {Geared.Analytics.Privacy.min_group_size()} people in a week has no dot.
      </p>
    </.card>

    <.card id="waterfall" title="From spend to lasting code">
      <CostViz.waterfall
        :if={@report.cost.total > 0}
        id="spend-waterfall"
        steps={Analytics.CostFlow.waterfall(@report.cost.rows, @report.cost.href)}
      />
      <.empty :if={@report.cost.total == 0}>No spend in this period.</.empty>
      <p class="mt-2 text-xs text-muted-foreground">
        Select an orange step to see its sessions, as in the flow below.
      </p>
    </.card>

    <.card id="flow" title="Where the money went">
      <.cost_flow cost={@report.cost} />
    </.card>

    <div class="grid gap-3 lg:grid-cols-2">
      <.card id="attention" title="Human attention">
        <.rows rows={[
          {"Prompts", "#{@report.attention.prompts}", nil, nil},
          {"Short prompts (under #{Geared.Analytics.Timing.short_threshold()} characters)",
           "#{@report.attention.short_prompts}",
           share_label(@report.attention.short_prompts, @report.attention.prompts), nil},
          {"Approvals by hand", "#{@report.attention.approvals}",
           if(@report.attention.approvals_per_session,
             do: "#{Float.round(@report.attention.approvals_per_session, 1)} / session"
           ), nil},
          {"Agents waiting for a person",
           if(@report.attention.waits > 0,
             do: "#{Float.round(@report.attention.wait_hours, 1)} h",
             else: "–"
           ),
           if(@report.attention.median_wait_seconds,
             do: "median #{duration(@report.attention.median_wait_seconds)}"
           ), nil}
        ]} />
        <p class="mt-3 text-xs text-muted-foreground">
          A short prompt such as "continue" is a push to an agent that stopped. Waiting is the time from the end of a turn to the next human prompt or the end of the session. A wait of more than 15 minutes is time away, so it does not count.
        </p>
        <.link
          id="attention-link"
          navigate={~p"/attention"}
          class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
        >
          See where human hours go
        </.link>
      </.card>
      <.card id="work-types" title="What the sessions did">
        <.rows rows={
          for w <- @report.work_types do
            {String.capitalize(w.type), "#{w.sessions} sessions",
             if(w.spend, do: usd(w.spend), else: "–"), nil}
          end
        } />
        <.empty :if={@report.work_types == []} />
        <p class="mt-3 text-xs text-muted-foreground">
          From the tool calls of each session: code edits or commits, web reads (research), shell commands (operations), file reads only (reading), or no tools (chat).
        </p>
      </.card>
    </div>

    <.card id="trim" title="Trim: what to change">
      <ul :if={@report.findings != []} class="divide-y divide-border">
        <li :for={f <- @report.findings} id={"finding-#{f.id}"} class="flex items-start gap-3 py-3">
          <.icon name="hero-wrench-screwdriver" class="mt-0.5 size-4 shrink-0 text-accent-ink" />
          <div class="min-w-0 flex-1">
            <p class="font-medium">{f.title}</p>
            <p class="text-sm text-muted-foreground">{f.detail}</p>
            <.link
              :if={f[:savings]}
              id={"finding-#{f.id}-savings"}
              navigate={f.savings.link}
              class="mt-1 inline-block text-sm font-medium tabular-nums text-accent-ink hover:underline"
            >
              About {usd(f.savings.usd)} in this period
            </.link>
          </div>
          <.link
            navigate={f.link}
            class="shrink-0 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground hover:text-accent-ink"
          >
            See data
          </.link>
        </li>
      </ul>
      <.empty :if={@report.findings == []}>Nothing to trim in this period.</.empty>
    </.card>
    """
  end

  @dims [type: "Work type", team: "Team", agent: "Agent"]

  attr :cost, :map, required: true

  defp cost_flow(assigns) do
    charts =
      for {dim, label} <- @dims,
          rows = if(dim == :team, do: assigns.cost.team_rows, else: assigns.cost.rows),
          rows != nil,
          do: {dim, label, Geared.Analytics.CostFlow.chart(rows, dim, assigns.cost.href)}

    assigns = assign(assigns, dims: for({d, l, _} <- charts, do: {d, l}), charts: charts)

    ~H"""
    <p id="cost-waste" class="text-sm">
      <%= if @cost.total > 0 do %>
        Waste: <span class="font-semibold tabular-nums">{usd(@cost.waste)}</span>
        of {usd(@cost.total)}, {round(@cost.waste / @cost.total * 100)}% of the spend.
      <% else %>
        No spend in this period.
      <% end %>
    </p>
    <div class="mt-3 flex flex-wrap items-center gap-2 text-xs">
      <span class="text-muted-foreground">Second column:</span>
      <.pill_group>
        <button
          :for={{dim, label} <- @dims}
          id={"cost-by-#{dim}"}
          type="button"
          aria-pressed={to_string(dim == :type)}
          class="cost-dim rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground aria-pressed:bg-primary aria-pressed:text-primary-foreground aria-pressed:shadow-primary"
          phx-click={
            Enum.reduce(@dims, JS.set_attribute({"aria-pressed", "false"}, to: ".cost-dim"), fn {d, _},
                                                                                                js ->
              if d == dim,
                do: JS.show(js, to: "#cost-flow-#{d}"),
                else: JS.hide(js, to: "#cost-flow-#{d}")
            end)
            |> JS.set_attribute({"aria-pressed", "true"})
          }
        >
          {label}
        </button>
      </.pill_group>
    </div>
    <div
      :for={{dim, label, chart} <- @charts}
      id={"cost-flow-#{dim}"}
      class={["mt-3", dim != :type && "hidden"]}
    >
      <Viz.sankey
        id={"cost-sankey-#{dim}"}
        chart={chart}
        label={"Cost flow by #{String.downcase(label)}"}
        format={&usd/1}
      />
    </div>
    <p class="mt-2 text-xs text-muted-foreground">
      All agent spend of the period, followed to the code that is still in the default branch. The cost of a session is split evenly across its pull requests. Waste needs the intent to write code: a code session with no commit, a closed pull request, a revert, and the lines that are no longer in the default branch at the last check in the first 30 days after the merge. A research, operations, reading or chat session without a commit is not waste. Select a waste node to see its sessions.
    </p>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :interactive, :any, required: true
  attr :autonomous, :any, required: true
  attr :format, :any, required: true

  defp mode_bar(assigns) do
    total = assigns.interactive + assigns.autonomous
    assigns = assign(assigns, share: if(total > 0, do: assigns.interactive / total * 100))

    ~H"""
    <div id={@id}>
      <div class="flex items-baseline justify-between gap-2 text-sm">
        <span>{@label}</span>
        <span class="text-xs tabular-nums">
          <span class="text-accent-ink">{@format.(@interactive)}</span>
          <span class="text-muted-foreground">·</span>
          <span class="text-muted-foreground">{@format.(@autonomous)}</span>
        </span>
      </div>
      <div class="mt-1 flex h-2 overflow-hidden rounded-full bg-muted">
        <div :if={@share} class="bg-accent-ink" style={"width: #{@share}%"} />
        <div :if={@share} class="flex-1 bg-muted-foreground/50" />
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :question, :string, required: true
  attr :answer, :map, required: true

  defp answer(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="text-[11px] font-semibold uppercase tracking-[0.1em] text-accent-ink">{@label}</div>
      <p class="mt-1 text-sm text-muted-foreground">{@question}</p>
      <div class="mt-4 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span class="text-5xl font-bold leading-none tracking-tight">
          {@answer.value}
        </span>
        <span
          :if={@answer.delta}
          title="Change from the previous period"
          class={[
            "rounded-md px-1.5 py-0.5 text-[11px] tabular-nums",
            tone(elem(@answer.delta, 1))
          ]}
        >
          {elem(@answer.delta, 0)}
        </span>
        <span
          :if={match?({:full, _}, @answer[:seats])}
          id={"#{@id}-full"}
          class="text-sm tabular-nums text-muted-foreground"
        >
          {elem(@answer.seats, 1)} with seats
        </span>
      </div>
      <p class="mt-4 text-sm">{@answer.sentence}</p>
      <p
        :if={@answer[:seats] == :no_price}
        id={"#{@id}-no-seat-price"}
        class="mt-3 text-xs text-muted-foreground"
      >
        No seat price is set, so Cost counts only usage. <.link
          navigate={~p"/settings"}
          class="underline"
        >Set seat prices</.link>.
      </p>
      <div :if={@answer[:size]} id={"#{@id}-size"} class="mt-3 text-sm">
        <span class="text-muted-foreground">Median size of a delivery:</span>
        <span class="font-semibold tabular-nums">{@answer.size.value}</span>
        <span
          :if={@answer.size.delta}
          title="Change from the previous period"
          class={[
            "ml-1 rounded-md px-1.5 py-0.5 text-[11px] tabular-nums",
            tone(elem(@answer.size.delta, 1))
          ]}
        >
          {elem(@answer.size.delta, 0)}
        </span>
        <p class="mt-1 text-xs text-muted-foreground">
          Lines added plus lines deleted, from {@answer.size.sample} of interactive sessions. Direct pushes have no line counts, so the median does not include them.
        </p>
      </div>
      <p
        :if={@answer[:size] && @answer.size.warning}
        id={"#{@id}-size-warning"}
        class="mt-3 flex gap-2 text-xs text-warning"
      >
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.size.warning}
      </p>
      <p :if={@answer[:caveat]} class="mt-3 flex gap-2 text-xs text-warning">
        <.icon name="hero-exclamation-triangle-micro" class="mt-0.5 size-4 shrink-0" />{@answer.caveat}
      </p>
    </div>
    """
  end

  defp tone(:good), do: "bg-success/15 text-success"
  defp tone(:bad), do: "bg-warning/15 text-warning"
  defp tone(:neutral), do: "bg-muted text-muted-foreground"
end
