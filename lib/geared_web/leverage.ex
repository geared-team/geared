defmodule GearedWeb.Leverage do
  @moduledoc """
  The leverage report of the person page: the three answers, the leverage
  map, the cost flow, human attention and work types. The home page uses
  the same answers, links and trim findings. The usage page shows the cost
  flow (`money/1`) and the attention page shows human attention, work
  types and the session modes (`attention_cards/1`) for everyone or one
  team, from the same functions, so the pages never disagree.
  """

  use GearedWeb, :html

  alias Geared.Analytics
  alias GearedWeb.{Answers, CostViz, Metrics, Viz}

  @doc """
  The data of the report for the filters. `period` is
  `Geared.Analytics.period/1`. The links to other pages carry `range_query`,
  the window of the page (`GearedWeb.DateRange.query/1`). On a person page,
  `who` names the person in the text: "you" or their name.
  """
  def report_data(filters, period \\ nil, range_query \\ %{}, who \\ nil) do
    first =
      Analytics.concurrently(%{
        period: fn -> period || Analytics.period(filters) end,
        attention: fn -> Analytics.attention(filters) end,
        work_types: fn -> Analytics.work_types(filters) end,
        money: fn -> money_data(filters, range_query) end,
        synced: fn -> GearedWeb.Freshness.pull_requests() end
      })

    period = first.period

    second =
      Analytics.concurrently(%{
        findings: fn -> Analytics.findings(filters, period.overview, who || "people") end,
        trails: fn -> trails(filters, period.human) end,
        modes: fn -> Analytics.mode_split(filters, period.overview.total) end
      })

    first
    |> Map.merge(second)
    |> Map.merge(%{
      answers: Answers.answers(period.overview.total, period.previous, period.context),
      findings: Enum.map(second.findings, &with_range(&1, range_query)),
      map_who: who || "a team",
      links: links(filters, range_query)
    })
  end

  @doc """
  The data of `attention_cards/1`: human attention, work types and the
  session modes. `total` is the total of `Geared.Analytics.overview/1`.
  """
  def attention_data(filters, total) do
    Analytics.concurrently(%{
      attention: fn -> Analytics.attention(filters) end,
      work_types: fn -> Analytics.work_types(filters) end,
      modes: fn -> Analytics.mode_split(filters, total) end
    })
  end

  @doc "The data of `money/1`: the cost flow and the share of priced tokens."
  def money_data(filters, range_query) do
    Analytics.concurrently(%{
      cost: fn -> cost_data(filters, range_query) end,
      priced: fn -> Analytics.priced(filters) end
    })
  end

  @doc """
  The lists behind the three answers: the sessions of the spend, and the
  merged and the escaped pull requests. The pull request table has no
  person filter, so a person page has no pull request links. The answers
  count deliveries merged in the period, also direct pushes, and the
  table has the pull requests with a link in the period, so the counts
  can differ.
  """
  def links(filters, range_query) do
    prs = fn dims ->
      if is_nil(filters[:person]),
        do: GearedWeb.Filters.path(range_query, filters, "/outcomes#pull-requests", dims)
    end

    %{
      ratio: prs.(slip: "merged"),
      friction: GearedWeb.Filters.path(range_query, filters, "/sessions"),
      slip: prs.(escaped: "1")
    }
  end

  @doc """
  The findings of the area of a page: the trim findings whose link opens
  one of `paths`, with links that open the window of `range_query`.
  """
  def area_findings(filters, paths, range_query) do
    filters
    |> Analytics.findings()
    |> Enum.filter(&(URI.parse(&1.link).path in paths))
    |> Enum.map(&with_range(&1, range_query))
  end

  @doc """
  The finding with links that open the window of `range_query`, also a
  custom range that `Geared.Analytics.Trim` cannot name.
  """
  def with_range(finding, range_query) when range_query == %{}, do: finding

  def with_range(finding, range_query) do
    finding
    |> Map.update!(:link, &range_link(&1, range_query))
    |> Map.update!(:savings, fn
      %{link: link} = savings -> %{savings | link: range_link(link, range_query)}
      nil -> nil
    end)
  end

  defp range_link(link, range_query) do
    uri = URI.parse(link)

    query =
      (uri.query || "")
      |> URI.decode_query()
      |> Map.drop(~w(range from to))
      |> Map.merge(range_query)

    URI.to_string(%{uri | query: URI.encode_query(query)})
  end

  # The cost flow at its finest grain, and the link of each waste node to
  # the list of its sessions, for the same window and filters.
  defp cost_data(filters, range_query) do
    rows = Analytics.CostFlow.rows(filters)

    %{
      rows: rows,
      total: Enum.sum_by(rows, & &1.cost),
      waste: Analytics.CostFlow.waste(rows),
      href: &GearedWeb.Filters.path(range_query, filters, "/waste", kind: &1)
    }
  end

  # For one person, the map shows one trail with the person's name.
  defp trails(%{person: person} = filters, human) when is_binary(person) do
    points = filters |> Analytics.leverage_trail(human) |> Map.values() |> List.flatten()
    if points == [], do: %{}, else: %{(person |> String.split("@") |> hd()) => points}
  end

  defp trails(filters, human), do: Analytics.leverage_trail(filters, human)

  attr :report, :map, required: true
  slot :after_answers, doc: "content under the three answers"

  def report(assigns) do
    ~H"""
    <section id="answers" class="grid gap-3 lg:grid-cols-3">
      <.answer
        id="ratio"
        label="Leverage"
        question="How much do agents deliver per hour of human attention?"
        answer={@report.answers.ratio}
        href={@report.links.ratio}
        link="Open the merged pull requests"
      />
      <.answer
        id="friction"
        label="Cost"
        question="What does each delivered change cost in tokens, at API list price?"
        answer={@report.answers.friction}
        href={@report.links.friction}
        link="Open the sessions"
      />
      <.answer
        id="slip"
        label="Slip"
        question="Does what the agents deliver last?"
        answer={@report.answers.slip}
        href={@report.links.slip}
        link="Open the escaped pull requests"
      />
    </section>
    <GearedWeb.Freshness.pull_requests_line id="answers-synced" data={@report.synced} class="-mt-3" />

    {render_slot(@after_answers)}

    <.card id="leverage" title="Leverage map: last 4 weeks" synced={@report.synced}>
      <div class="mx-auto max-w-3xl">
        <Viz.leverage_map id="leverage-map" trails={@report.trails} />
      </div>
      <p class="mt-2 text-xs text-muted-foreground">
        Each dot is one week of work by {@report.map_who}: human hours across, deliveries of interactive sessions up (merged pull requests and direct pushes). The rays are ratios: a dot on a steeper ray gets more changes from each hour. The largest dot is this week.
      </p>
    </.card>

    <.money cost={@report.money.cost} priced={@report.money.priced} synced={@report.synced} />

    <.attention_cards
      attention={@report.attention}
      work_types={@report.work_types}
      modes={@report.modes}
      synced={@report.synced}
    />
    """
  end

  @doc "The cost waterfall and the money flow: where the spend went, down to lasting code."
  attr :cost, :map, required: true, doc: "`cost` of `money_data/2`"
  attr :priced, :map, required: true, doc: "`priced` of `money_data/2`"
  attr :synced, :map, default: nil, doc: "as on `GearedWeb.CoreComponents.card/1`"
  attr :teams?, :boolean, default: false, doc: "whether the flow offers a team column"

  def money(assigns) do
    ~H"""
    <.card id="waterfall" title="From spend to lasting code" synced={@synced}>
      <CostViz.waterfall
        :if={@cost.total > 0}
        id="spend-waterfall"
        steps={Analytics.CostFlow.waterfall(@cost.rows, @cost.href)}
      />
      <.empty :if={@cost.total == 0}>No spend in this period.</.empty>
      <CostViz.priced id="waterfall-priced" priced={@priced} class="mt-2" />
      <p class="mt-2 text-xs text-muted-foreground">
        Select an orange step to see its sessions, as in the flow below. These steps are measured spend. The savings on the Context page are estimates of what a change in work could save, and Geared never adds them to these numbers.
      </p>
    </.card>

    <.card id="flow" title="Where the money went" synced={@synced}>
      <.cost_flow cost={@cost} teams?={@teams?} />
    </.card>
    """
  end

  @doc "The session modes, human attention and the work types of the sessions."
  attr :attention, :map, required: true
  attr :work_types, :list, required: true
  attr :modes, :map, required: true
  attr :synced, :map, default: nil, doc: "as on `GearedWeb.CoreComponents.card/1`"
  attr :link, :boolean, default: true, doc: "false on the attention page itself"

  def attention_cards(assigns) do
    ~H"""
    <.card id="modes" title="Interactive and autonomous sessions" synced={@synced}>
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
          interactive={@modes.interactive[key]}
          autonomous={@modes.autonomous[key]}
          format={format}
        />
      </div>
      <p class="mt-3 text-xs text-muted-foreground">
        <span class="mr-1 inline-block size-2.5 rounded-sm bg-accent-ink" />Interactive: a person works in the session.
        <span class="ml-3 mr-1 inline-block size-2.5 rounded-sm bg-muted-foreground/50" />Autonomous: the agent runs alone, for example <code>claude -p</code>,
        <code>codex exec</code>
        or a CI job.
        Changes per human hour count only the deliveries of interactive sessions: merged pull requests and direct pushes. Geared calls a session autonomous only when the agent says so and no person acted in it.
      </p>
    </.card>

    <div class="grid gap-3 lg:grid-cols-2">
      <.card id="attention" title="Human attention">
        <.rows rows={[
          {"Prompts", "#{@attention.prompts}", nil, nil},
          {"Short prompts (under #{Geared.Analytics.Timing.short_threshold()} characters)",
           "#{@attention.short_prompts}", share_label(@attention.short_prompts, @attention.prompts),
           nil},
          {Metrics.name(:approvals_by_hand), "#{@attention.approvals}",
           if(@attention.approvals_per_session,
             do: "#{Float.round(@attention.approvals_per_session, 1)} / session"
           ), nil},
          {"Agents waiting for a person",
           if(@attention.waits > 0,
             do: "#{Float.round(@attention.wait_hours, 1)} h",
             else: "–"
           ),
           if(@attention.median_wait_seconds,
             do: "median #{duration(@attention.median_wait_seconds)}"
           ), nil}
        ]} />
        <p class="mt-3 text-xs text-muted-foreground">
          A short prompt such as "continue" is a push to an agent that stopped. Waiting is the time from the end of a turn to the next human prompt or the end of the session. A wait of more than 15 minutes is time away, so it does not count.
        </p>
        <.link
          :if={@link}
          id="attention-link"
          navigate={~p"/attention"}
          class="mt-2 inline-block text-sm font-medium text-accent-ink hover:underline"
        >
          See where human hours go
        </.link>
      </.card>
      <.card id="work-types" title="What the sessions did">
        <.rows rows={
          for w <- @work_types do
            {String.capitalize(w.type), "#{w.sessions} sessions",
             if(w.spend, do: usd(w.spend), else: "–"), nil}
          end
        } />
        <.empty :if={@work_types == []} />
        <p class="mt-3 text-xs text-muted-foreground">
          From the tool calls of each session: code edits or commits, web reads (research), shell commands (operations), file reads only (reading), or no tools (chat).
        </p>
      </.card>
    </div>
    """
  end

  @doc "The trim findings: what to change, with links to the data."
  attr :findings, :list, required: true
  attr :title, :string, default: "Trim: what to change"
  attr :synced, :map, default: nil, doc: "the long sessions finding reads merged pull requests"
  slot :inner_block, doc: "content under the findings"

  def trim(assigns) do
    ~H"""
    <.card id="trim" title={@title} synced={@synced}>
      <ul :if={@findings != []} class="divide-y divide-border">
        <li :for={f <- @findings} id={"finding-#{f.id}"} class="flex items-start gap-3 py-3">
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
              About {usd(f.savings.usd)} in this period, an estimate at list prices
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
      <.empty :if={@findings == []}>Nothing to trim in this period.</.empty>
      {render_slot(@inner_block)}
    </.card>
    """
  end

  @dims [type: "Work type", team: "Team", agent: "Agent"]

  attr :cost, :map, required: true
  attr :teams?, :boolean, required: true

  defp cost_flow(assigns) do
    charts =
      for {dim, label} <- @dims,
          dim != :team or assigns.teams?,
          do:
            {dim, label,
             Geared.Analytics.CostFlow.chart(assigns.cost.rows, dim, assigns.cost.href)}

    assigns = assign(assigns, dims: for({d, l, _} <- charts, do: {d, l}), charts: charts)

    ~H"""
    <p id="cost-waste" class="text-sm">
      <%= if @cost.total > 0 do %>
        Spend with no lasting code: <span class="font-semibold tabular-nums">{usd(@cost.waste)}</span>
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
          id={"cost-dim-#{dim}"}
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
      All agent spend of the period, followed to the code that is still in the default branch. The cost of a session is split evenly across its pull requests. Spend with no lasting code needs the intent to write code: code sessions with no commit, closed pull requests, reverted pull requests, and the lines that are no longer in the default branch at the last check in the first 30 days after the merge (rewritten within 30 days). A research, operations, reading or chat session without a commit does not count here. Select an orange node to see its sessions.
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
  attr :href, :string, default: nil, doc: "the list behind the answer"
  attr :link, :string, default: nil

  defp answer(assigns) do
    ~H"""
    <div id={@id} class="flex min-w-0 flex-col rounded-2xl border border-border bg-card p-5">
      <div class="text-[11px] font-semibold uppercase tracking-[0.1em] text-accent-ink">{@label}</div>
      <p class="mt-1 text-sm text-muted-foreground">{@question}</p>
      <div class="mt-4 flex flex-wrap items-baseline gap-x-3 gap-y-1">
        <span class="text-5xl font-bold leading-none tracking-tight">
          {@answer.value}
        </span>
        <.change :if={@answer.change} id={"#{@id}-change"} change={@answer.change} />
      </div>
      <p id={"#{@id}-metric"} class="mt-2 text-xs text-muted-foreground">
        {Metrics.label(@answer.metric)}
        <.low_confidence
          :if={@answer.low_confidence}
          id={"#{@id}-low-confidence"}
          n={elem(@answer.low_confidence, 0)}
          unit={elem(@answer.low_confidence, 1)}
          class="ml-1"
        />
      </p>
      <p class="mt-4 text-sm">{@answer.sentence}</p>
      <div :if={@answer[:size]} id={"#{@id}-size"} class="mt-3 text-sm">
        <span class="text-muted-foreground">{Metrics.name(:median_size)}:</span>
        <span class="font-semibold tabular-nums">{@answer.size.value}</span>
        <.change :if={@answer.size.change} change={@answer.size.change} class="ml-1" />
        <.low_confidence
          :if={@answer.size.low_confidence}
          n={elem(@answer.size.low_confidence, 0)}
          unit={elem(@answer.size.low_confidence, 1)}
          class="ml-1"
        />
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
      <.link
        :if={@href}
        id={"#{@id}-link"}
        navigate={@href}
        class="mt-auto pt-4 text-sm font-medium text-accent-ink hover:underline"
      >
        {@link} <.icon name="hero-arrow-right-micro" class="size-4" />
      </.link>
    </div>
    """
  end
end
