defmodule GearedWeb.DashboardLive do
  @moduledoc """
  The spend page at `/spend`: what do we spend, and do we stay in budget?
  It follows the page anatomy of `docs/vision.md`:

  1. The question, as the title.
  2. The answer: the spend with its change, and the forecast of the month
     against the budget (`GearedWeb.Answers.spend/4`). One freshness line.
  3. Breakdown: the spend by day or week as bars, and the budget of this
     month with its forecast.
  4. The findings of the area.
  5. One table with a switch (`split`): the spend by person with the
     Unassigned row (the default), by model with the unpriced mark, by
     repository, by agent, by issue key, and by team when the org uses
     teams (`breakdown/4`). It has pages, and its CSV export follows the
     switch. A second switch (`view=months`) shows the same dimension by
     month instead: the last 12 months as columns, with a total row
     (`months/4`). A link opens the sessions with the highest cost.
     "Export cost lines" downloads the long file of one row for each day,
     person, team, agent, model, repository and token type
     (`Geared.Analytics.CostLines`), for a spreadsheet pivot.
  6. Two small cards: the budget by month and the seats.

  A member sees the totals, not the spend or the names of other people.
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics, Seats}
  alias Geared.Analytics.{Allocation, CostLines, Health, Outcomes, Overview}
  alias GearedWeb.{Answers, Charts, CostViz, Leverage, Metrics, PageAnswer, Table}

  @splits [
    {"person", "Person"},
    {"model", "Model"},
    {"repo", "Repository"},
    {"agent", "Agent"},
    {"issue", "Issue"},
    {"team", "Team"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @doc """
  The breakdowns of the main table, as `{key, label}`. By team shows only
  when the org uses teams.
  """
  def splits(teams?), do: Enum.filter(@splits, &(teams? or elem(&1, 0) != "team"))

  # Only admins and leads see the spend of each person.
  defp visible?("person", access), do: access.visible == :all
  defp visible?(_split, _access), do: true

  defp split(params, teams?) do
    keys = for {key, _} <- splits(teams?), do: key
    if params["split"] in keys, do: params["split"], else: "person"
  end

  defp label(split), do: @splits |> List.keyfind(split, 0) |> elem(1)

  @doc "The columns of a breakdown, on the page and in the CSV export."
  def columns(split) do
    name = %{key: "name", label: label(split), numeric: false, csv: & &1.name}

    spend = %{
      key: "spend",
      label: "#{Metrics.name(:spend)} (USD)",
      numeric: true,
      csv: & &1.spend
    }

    share = %{
      key: nil,
      label: "Share of spend (%)",
      numeric: true,
      csv: &(&1[:share] && &1.share * 100)
    }

    # The part of the spend that is an estimate from tokens and list prices
    # (`Geared.Activity.Prices`). The page shows it when a row has one.
    estimated = %{
      key: "estimated",
      label: "Estimated (USD)",
      numeric: true,
      csv: &(&1[:estimated] || 0.0)
    }

    sessions = %{key: "sessions", label: "Sessions", numeric: true, csv: & &1[:sessions]}

    case split do
      "model" ->
        [
          name,
          %{
            key: "agent",
            label: "Agent",
            numeric: false,
            csv: &(&1[:agent] && agent_label(&1.agent))
          },
          %{key: "tokens", label: "Tokens", numeric: true, csv: & &1[:tokens]},
          spend,
          estimated
        ]

      "issue" ->
        [
          name,
          %{key: "prs", label: "Pull requests", numeric: true, csv: & &1.prs},
          %{key: "merged", label: "Merged", numeric: true, csv: & &1.merged},
          spend,
          estimated
        ]

      split when split in ["repo", "agent"] ->
        [name, sessions, spend, estimated, share]

      _person_or_team ->
        [name, spend, estimated, share]
    end
  end

  defp table(split, params) do
    default = if split == "person", do: {"name", "asc"}, else: {"spend", "desc"}
    Table.params(params, columns(split), default)
  end

  @doc "The columns of the cost lines CSV (`Geared.Analytics.CostLines.lines/1`)."
  def line_columns do
    for {key, label} <- [
          day: "Day",
          person: "Person",
          team: "Team",
          agent: "Agent",
          model: "Model",
          repo: "Repository",
          type: "Token type",
          tokens: "Tokens",
          cost: "#{Metrics.name(:spend)} (USD)"
        ],
        do: %{key: nil, label: label, numeric: key in [:tokens, :cost], csv: &Map.fetch!(&1, key)}
  end

  @doc """
  All rows of the breakdown of `params` (`split`, by person without it),
  for the CSV export, with the Unassigned and total rows last. A member
  gets no rows by person. With the table `cost-lines`, the cost lines of
  the range and filters, which name each person, so only admins and leads
  get them.
  """
  def export(range, access, %{"table" => "cost-lines"}) do
    if access.visible == :all,
      do:
        {:ok, "spend-cost-lines", line_columns(),
         CostLines.lines(DateRange.filters(range, access))},
      else: :error
  end

  def export(range, access, params) do
    split = split(params, Geared.Accounts.teams?())

    if visible?(split, access) do
      b = breakdown(split, range, access)
      rows = Table.sort(b.rows, table(split, params), columns(split)) ++ b.footer
      {:ok, "spend-by-" <> String.downcase(label(split)), columns(split), rows}
    else
      :error
    end
  end

  @doc """
  The rows of a breakdown of the spend, with the numbers of the cards that
  it replaced:

  - `rows`: the rows with a person, model, repository, agent, issue key or
    team. Each row has a `name`, an `id` for the DOM, an `href` or nil, the
    `spend` and the values of the other columns of `columns/1`.
  - `footer`: the rows that stay last: Unassigned, the pull requests
    without an issue key, and the total of the sessions for the repository
    and agent splits.
  - `coverage`: the share of the spend in `rows`, or nil.
  - `total`: the spend that the shares divide, or nil without shares.

  Person, model and team split the spend of the answer (`Analytics.headline/1`). Repository and
  agent split the whole cost of the sessions with an event in the range
  (`Geared.Analytics.Delivery.cost_split/1`), and issue the cost of the
  sessions of the agent pull requests (`Outcomes.spend_by_issue/1`). These
  two read data older than the raw rows, as the delivery page does, so all
  time starts at 1970.
  """
  def breakdown(split, range, access, now \\ DateTime.utc_now()) do
    filters = DateRange.filters(range, access, now: now)

    pr_filters =
      DateRange.filters(range, access, now: now, all_since: ~U[1970-01-01 00:00:00Z])

    rows(split, filters, pr_filters, range, access)
  end

  defp rows(split, filters, _pr_filters, range, access)
       when split in ["person", "model", "team"] do
    total = Analytics.headline(filters).cost

    {source, key, cost, estimates} =
      case split do
        "person" ->
          {Overview.spend_by_person(filters), &elem(&1, 0), &elem(&1, 1),
           Analytics.estimated_by(filters, "person")}

        "team" ->
          {Analytics.cost_by_team(filters), &elem(&1, 0), &elem(&1, 1),
           Analytics.estimated_by(filters, "team")}

        "model" ->
          models = Analytics.models(filters)

          {models, & &1.model, & &1.cost,
           %{nil => models |> Enum.filter(&is_nil(&1.model)) |> Enum.sum_by(&(&1.estimated || 0))}}
      end

    allocation = Allocation.split(source, total, key, cost)
    unassigned = allocation.unassigned |> unassigned() |> Map.put(:estimated, estimates[nil])

    %{
      rows:
        Enum.map(allocation.rows, fn r ->
          split |> row(r, total, range, access) |> Map.put_new(:estimated, estimates[key.(r)])
        end),
      footer: [
        if(split == "model",
          do: unassigned,
          else: Map.put(unassigned, :share, fraction(unassigned.spend, total))
        )
      ],
      coverage: allocation.coverage,
      total: total
    }
  end

  defp rows(split, _filters, pr_filters, range, access) when split in ["repo", "agent"] do
    c = Analytics.Delivery.cost_split(pr_filters)
    allocation = if split == "agent", do: c.agents, else: c.repos

    rows =
      for r <- allocation.rows do
        %{
          name: if(split == "agent", do: agent_label(r.name), else: r.name),
          id: slug(r.name),
          href: if(split == "repo", do: Filters.path(range, access, "/sessions", repo: r.name)),
          sessions: r.sessions,
          spend: r.cost,
          estimated: r.estimated,
          share: r.cost && fraction(r.cost, c.total)
        }
      end

    # A session takes its repository from its commits, its pull requests or
    # where it started, so Unassigned is not the spend with no lasting
    # code (`Geared.Analytics.waste/1`), and the row says so.
    unassigned =
      allocation.unassigned
      |> unassigned()
      |> Map.merge(%{
        estimated:
          max((c.estimated || 0.0) - Enum.sum_by(allocation.rows, &(&1.estimated || 0.0)), 0.0),
        share: fraction(allocation.unassigned, c.total),
        note:
          if(split == "repo",
            do:
              "the sessions with no commit, pull request or start repository. It is not the spend with no lasting code."
          )
      })

    total = %{
      name: "All sessions",
      id: "total",
      href: nil,
      spend: c.total,
      estimated: c.estimated,
      total: true
    }

    %{rows: rows, footer: [unassigned, total], coverage: allocation.coverage, total: c.total}
  end

  defp rows("issue", _filters, pr_filters, _range, _access) do
    {keyed, none} = pr_filters |> Outcomes.spend_by_issue() |> Enum.split_with(& &1.key)

    to_row = fn i ->
      %{
        name: i.key || "No issue key",
        id: if(i.key, do: slug(i.key), else: "none"),
        href: nil,
        prs: i.prs,
        merged: i.merged,
        spend: i.cost,
        estimated: i.estimated
      }
    end

    %{rows: Enum.map(keyed, to_row), footer: Enum.map(none, to_row), coverage: nil, total: nil}
  end

  defp row("person", {person, spend}, total, range, _access),
    do: %{
      name: person,
      id: slug(person),
      href: ~p"/people/#{person}?#{DateRange.query(range)}",
      spend: spend,
      share: fraction(spend, total)
    }

  defp row("team", {team, cost}, total, range, access),
    do: %{
      name: team,
      id: slug(team),
      href: Filters.path(range, access, "/sessions", team: team),
      spend: cost,
      share: cost && fraction(cost, total)
    }

  defp row("model", m, _total, range, access),
    do: %{
      name: m.model,
      id: slug("#{m.model}-#{m.agent}"),
      href: Filters.path(range, access, "/sessions", model: m.model, agent: m.agent),
      agent: m.agent,
      tokens: m.tokens,
      spend: m.cost,
      estimated: m.estimated
    }

  defp unassigned(spend), do: %{name: "Unassigned", id: "unassigned", href: nil, spend: spend}

  defp fraction(_spend, total) when total == 0, do: nil
  defp fraction(spend, total), do: spend / total

  defp slug(name), do: String.replace(name, ~r/[^\w-]/, "-")

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(
      socket,
      params,
      :team,
      fn socket ->
        split = split(params, socket.assigns.teams?)

        socket
        |> assign(
          agent: blank(params["agent"]),
          split: split,
          months?: params["view"] == "months",
          table: table(split, params)
        )
        |> load()
      end
    )
  end

  @impl true
  def handle_info({:ingested, _signal}, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    %{range: range, access: access, split: split, table: table, months?: months?} = socket.assigns
    now = DateTime.utc_now()
    filters = DateRange.filters(range, access, now: now)
    days = DateRange.days(range, now: now)
    range_query = DateRange.query(range)

    bucket =
      cond do
        days <= 2 -> "hour"
        days <= 92 -> "day"
        true -> "week"
      end

    previous = PageAnswer.previous(filters, &Analytics.headline/1)
    cost = Analytics.headline(filters).cost
    series = Analytics.series(filters, bucket)
    agents = Analytics.agents()

    assign(socket,
      agents: agents,
      answer: Answers.spend(cost, previous && previous.cost, range, filters),
      compared: previous != nil,
      bucket: bucket,
      buckets: series.buckets,
      markers: Geared.Annotations.markers(filters, bucket),
      agent_series: Enum.map(agents, &{&1, agent_label(&1), agent_color(&1)}),
      cost_by: Map.new(series.rows, &{{&1.bucket, &1.agent}, &1[:cost] || 0}),
      seats: Analytics.seats(filters, Seats.counts(), filters.until),
      priced: Analytics.priced(filters),
      splits: splits(socket.assigns.teams?),
      empty?: agents == []
    )
    # These cards load after the others, so the page is not slower.
    |> assign_async(:breakdown, fn ->
      breakdown =
        cond do
          not visible?(split, access) -> nil
          months? -> months(split, range, filters, now)
          true -> page(split, range, access, now, table)
        end

      {:ok, %{breakdown: breakdown}}
    end)
    |> assign_async(:burn, fn -> {:ok, %{burn: Analytics.Burn.burn(filters, now)}} end)
    |> assign_async(:budgets, fn -> {:ok, %{budgets: budgets(filters, now)}} end)
    |> assign_async(:findings, fn ->
      {:ok, %{findings: Leverage.area_findings(filters, ["/spend", "/waste"], range_query)}}
    end)
    # Cursor sends cost only through OpenTelemetry, on the Enterprise plan.
    |> assign_async(:cursor_gap, fn ->
      cursor? = "cursor" in agents and filters[:agent] in [nil, "cursor"]

      {:ok, %{cursor_gap: if(cursor?, do: Health.gap(Map.put(filters, :agent, "cursor"), :otel))}}
    end)
  end

  @month_rows 15

  @doc """
  The spend by month of `split` for the last 12 months to the newest event
  (`Geared.Analytics.CostLines.by_month/2`), whatever the range: the
  #{@month_rows} rows with the highest total, then one row for the others,
  the Unassigned row and the total row. The months add up to the spend of
  each month, so repository, agent and issue count the cost of the
  requests in the month, not the whole cost of the sessions as the table
  above.
  """
  def months(split, range, filters, now \\ DateTime.utc_now()) do
    m = CostLines.by_month(%{filters | until: DateRange.data_end(range.data_until, now)}, split)
    {named, unassigned} = Enum.split_with(m.rows, & &1.name)
    {top, rest} = Enum.split(named, @month_rows)

    others =
      if rest != [],
        do: [
          Map.merge(CostLines.add(rest, m.months), %{name: "#{length(rest)} others", id: "others"})
        ],
        else: []

    rows =
      for r <- top, do: Map.merge(r, %{name: name(split, r.name), id: slug(r.name)})

    footer =
      Enum.map(unassigned, &Map.merge(&1, %{name: "Unassigned", id: "unassigned"})) ++
        [Map.merge(m.total, %{name: "Total", id: "total", total?: true})]

    %{view: "months", split: split, months: m.months, rows: rows ++ others, footer: footer}
  end

  defp name("agent", agent), do: agent_label(agent)
  defp name(_split, name), do: name

  # The breakdown with the sorted rows of the current page of the table,
  # and whether a row of any page has an estimated cost.
  defp page(split, range, access, now, table) do
    b = breakdown(split, range, access, now)
    {rows, table} = b.rows |> Table.sort(table, columns(split)) |> Table.slice(table)
    estimated? = Enum.any?(b.rows ++ b.footer, &((&1[:estimated] || 0) > 0))
    Map.merge(b, %{rows: rows, table: table, split: split, estimated?: estimated?})
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header>
        Spend
        <:line>What do we spend, and do we stay in budget?</:line>
      </.page_header>

      <div
        :if={@empty?}
        id="empty"
        class="rounded-2xl border border-dashed border-border bg-card p-10 text-center"
      >
        <h2 class="font-display text-2xl font-semibold tracking-[-0.03em]">
          No agent data yet
        </h2>
        <p class="mt-2 text-sm text-muted-foreground">
          Point Claude Code or Codex at this server, or import local history. Data shows here after the first export.
        </p>
        <.button navigate={~p"/setup"} variant="primary" class="mt-5">Connect an agent</.button>
      </div>

      <div :if={length(@agents) > 1} id="agent-filter" class="flex flex-wrap items-center gap-2">
        <.pill_group>
          <.pill
            :for={agent <- [nil | @agents]}
            id={"agent-#{agent || "all"}"}
            active={agent == @agent}
            patch={GearedWeb.Table.with_query(@range, agent: agent)}
          >
            {if agent, do: agent_label(agent), else: "All agents"}
          </.pill>
        </.pill_group>
      </div>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <PageAnswer.answer range={@range} compared={@compared}>
        {@answer}
        <.async_result :let={burn} assign={@burn}>
          <span id="answer-forecast">{Answers.spend_forecast(burn)}</span>
        </.async_result>
      </PageAnswer.answer>
      <CostViz.priced id="spend-priced" priced={@priced} class="-mt-3" />

      <div class="grid gap-3 lg:grid-cols-2">
        <.card id="trend-cost" title={"Spend by #{@bucket}, USD"}>
          <Charts.stacked_columns
            id="chart-cost"
            buckets={@buckets}
            series={@agent_series}
            values={@cost_by}
            format={&usd_short/1}
            bucket_label={&bucket_label(&1, @bucket)}
            markers={@markers}
          />
          <p :if={@markers != []} id="markers-note" class="mt-3 text-xs text-muted-foreground">
            Vertical lines mark changes. Open
            <.link navigate={~p"/changes"} class="underline hover:text-foreground">Changes</.link>
            to compare the numbers before and after each one.
          </p>
          <GearedWeb.HealthLive.gap
            id="cursor-cost-gap"
            signal={:otel}
            label="Cursor cost (OpenTelemetry)"
            gap={@cursor_gap.result}
          />
        </.card>

        <.card id="burn-up" title="Budget this month">
          <.async_result :let={burn} assign={@burn}>
            <:loading><.loading_card /></:loading>
            <.burn_up burn={burn} agent={@agent} />
          </.async_result>
        </.card>
      </div>

      <.async_result :let={findings} assign={@findings}>
        <:loading>
          <.card id="trim" title="What to change">
            <p class="py-6 text-center text-sm text-muted-foreground">Loading the findings...</p>
          </.card>
        </:loading>
        <Leverage.trim findings={findings} title="What to change" />
      </.async_result>

      <.card
        id="spend-breakdown"
        title={"Spend by #{String.downcase(label(@split))}#{if @months?, do: " and month"}"}
      >
        <div class="mb-3 flex flex-wrap items-center justify-between gap-2">
          <nav id="split-switch" aria-label="Breakdown">
            <.pill_group>
              <.pill
                :for={{key, label} <- @splits}
                id={"split-#{key}"}
                active={@split == key}
                patch={
                  Table.with_query(@range,
                    split: if(key != "person", do: key),
                    sort: nil,
                    dir: nil,
                    page: nil
                  )
                }
              >
                By {String.downcase(label)}
              </.pill>
            </.pill_group>
          </nav>
          <nav id="view-switch" aria-label="View">
            <.pill_group>
              <.pill
                :for={{key, label} <- [{nil, "Total"}, {"months", "By month"}]}
                id={"view-#{key || "total"}"}
                active={@months? == (key == "months")}
                patch={Table.with_query(@range, view: key, sort: nil, dir: nil, page: nil)}
              >
                {label}
              </.pill>
            </.pill_group>
          </nav>
        </div>
        <.async_result :let={b} assign={@breakdown}>
          <:loading><.loading_card /></:loading>
          <p :if={is_nil(b)} id="spend-hidden" class="text-sm text-muted-foreground">
            Only admins and leads see the spend of each person. Your own spend is on <.link
              navigate={~p"/people/#{@current_scope.user.email}"}
              class="underline"
            >
              your page
            </.link>.
          </p>
          <.breakdown_table :if={b && b[:view] != "months"} breakdown={b} range={@range} />
          <.month_table :if={b && b[:view] == "months"} months={b} />
        </.async_result>
        <div :if={@access.visible == :all} class="mt-3 flex flex-wrap items-center gap-x-4 gap-y-2">
          <.link
            id="costliest-sessions"
            navigate={Filters.path(@range, @access, "/sessions", sort: "cost", dir: "desc")}
            class="text-sm font-medium text-accent-ink hover:underline"
          >
            Open the costliest sessions
          </.link>
          <.button
            id="cost-lines-export"
            href={"/export/cost-lines?" <> URI.encode_query(Map.drop(@range.query, ~w(page split sort dir view)))}
          >
            <.icon name="hero-arrow-down-tray-micro" class="size-4" /> Export cost lines as CSV
          </.button>
        </div>
        <p
          :if={@access.visible == :all}
          id="cost-lines-note"
          class="mt-2 text-xs text-muted-foreground"
        >
          Cost lines have one row for each day, person, team, agent, model, repository and token type, for a pivot table.
        </p>
      </.card>

      <div class="grid gap-3 md:grid-cols-2">
        <.card id="budget-months" title="Budget and actual by month">
          <.async_result :let={budgets} assign={@budgets}>
            <:loading><.loading_card /></:loading>
            <.budget_months budgets={budgets} />
          </.async_result>
        </.card>

        <.card id="seats" title="Seats">
          <.seats seats={@seats} access={@access} range={@range} />
        </.card>
      </div>
    </Layouts.app>
    """
  end

  defp loading_card(assigns) do
    ~H"""
    <p class="py-10 text-center text-sm text-muted-foreground">Loading the data...</p>
    """
  end

  attr :months, :map, required: true, doc: "the result of `months/4`"

  # The spend by month: a row for each value of the split, a column for
  # each month, and the total of the 12 months last.
  defp month_table(assigns) do
    ~H"""
    <p :if={@months.months == []} id="spend-months-none" class="text-sm text-muted-foreground">
      No model request in the last 12 months.
    </p>
    <div :if={@months.months != []}>
      <div class="mb-3">
        <Table.copy id="spend-months-copy" table="spend-months-table" />
      </div>
      <div class="overflow-x-auto">
        <table id="spend-months-table" class="w-full text-sm">
          <thead>
            <tr>
              <.th>{label(@months.split)}</.th>
              <.th :for={m <- @months.months} numeric>{month_label(m, @months.months)}</.th>
              <.th numeric>12 months</.th>
            </tr>
          </thead>
          <tbody class="text-xs">
            <tr
              :for={row <- @months.rows ++ @months.footer}
              id={"spend-months-#{row.id}"}
              class={[
                "border-t border-border",
                row.id == "unassigned" && "text-muted-foreground",
                row[:total?] && "font-medium"
              ]}
            >
              <td class="max-w-56 truncate py-2.5 pr-4 text-sm" title={row.name}>{row.name}</td>
              <td
                :for={m <- @months.months}
                class="whitespace-nowrap py-2.5 pr-4 text-right tabular-nums"
              >
                {if row.costs[m], do: usd(row.costs[m]), else: "–"}
              </td>
              <td class="whitespace-nowrap py-2.5 text-right tabular-nums">
                {if row.total, do: usd(row.total), else: "–"}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    <.how id="spend-months-how">
      <p>
        By month shows the last 12 months to the newest data, whatever the range above. The filters apply. Each month counts the cost of the model requests in the month, at API list price, so the total row is the spend of each month. A session with two repositories or issue keys splits its cost evenly across them. Unassigned is the cost of the requests without a value, such as a session without a repository.
      </p>
    </.how>
    """
  end

  # The month in a column header: "Nov", with the year on the first column
  # and on January.
  defp month_label(month, [first | _]) do
    if month == first or month.month == 1,
      do: Calendar.strftime(month, "%b %Y"),
      else: Calendar.strftime(month, "%b")
  end

  attr :breakdown, :map, required: true, doc: "the result of `page/5`, with its own `split`"
  attr :range, :map, required: true

  # The one table of the page: the rows of the breakdown, then its footer
  # rows, which keep their place in every sort. The columns come from the
  # split of the loaded rows, not from the URL, so the old rows show with
  # their own columns while a new split loads.
  defp breakdown_table(assigns) do
    %{split: split, table: table} = assigns.breakdown

    columns =
      Enum.filter(columns(split), &(&1.key != "estimated" or assigns.breakdown.estimated?))

    assigns = assign(assigns, split: split, columns: columns, table: table)

    ~H"""
    <div :if={@table.total > 0} class="mb-3">
      <Table.tools for="spend-table" export="spend" range={@range} total={@table.total} />
    </div>
    <div class="overflow-x-auto">
      <table id="spend-table" class="w-full text-sm">
        <thead>
          <tr>
            <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @breakdown.rows ++ @breakdown.footer}
            id={"spend-#{row.id}"}
            class={[
              "border-t border-border",
              row.id == "unassigned" && "text-muted-foreground",
              row[:total] && "font-medium"
            ]}
          >
            <td
              :for={c <- @columns}
              class={[
                "py-2.5 pr-4 last:pr-0",
                if(c.numeric, do: "text-right tabular-nums", else: "text-sm")
              ]}
            >
              <.link
                :if={c.key == "name" and row.href}
                navigate={row.href}
                class="hover:text-accent-ink"
              >
                {row.name}
              </.link>
              <span :if={c.key != "name" or !row.href}>{cell(c, row, @breakdown.total)}</span>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <Table.pager :if={@table.total > 0} id="spend-pager" table={@table} range={@range} />
    <p
      :for={row <- @breakdown.footer}
      :if={row[:note]}
      id={"spend-#{row.id}-note"}
      class="mt-3 text-xs text-muted-foreground"
    >
      {row.name}: {row.note}
    </p>
    <CostViz.coverage
      :if={@breakdown.coverage}
      id="spend-coverage"
      noun={coverage_noun(@split)}
      coverage={@breakdown.coverage}
    />
    <p class="mt-3 text-xs text-muted-foreground">{note(@split)}</p>
    <.how id="spend-how">
      <p>{how_text(@split)}</p>
    </.how>
    """
  end

  # A cell shows the CSV value of its column, with the format of money,
  # tokens and shares of `total`. A missing value is a dash.
  defp cell(%{key: "spend"}, row, _total), do: usd(row.spend)

  defp cell(%{key: "estimated"}, row, _total),
    do: if((row[:estimated] || 0) > 0, do: usd(row.estimated), else: "–")

  defp cell(%{key: "tokens"}, row, _total),
    do: if(row[:tokens], do: compact(row.tokens), else: "–")

  defp cell(%{key: key}, %{total: true}, _total) when key not in ["name", "spend"], do: ""

  defp cell(%{key: nil}, row, total),
    do: if(row[:share], do: share_label(row.spend, total), else: "–")

  defp cell(column, row, _total), do: column.csv.(row) || "–"

  defp coverage_noun("person"), do: "People"
  defp coverage_noun("model"), do: "Models"
  defp coverage_noun("repo"), do: "Repositories"
  defp coverage_noun("agent"), do: "Agents"
  defp coverage_noun("team"), do: "Teams"

  defp note("person"),
    do: "The spend of each person at API list price. A person opens their page."

  defp note("model"), do: "The spend of each model at API list price. A model opens its sessions."
  defp note("team"), do: "The spend of each team at API list price. A team opens its sessions."

  defp note("issue"),
    do:
      "The spend of the sessions of the agent pull requests, by the issue key of each pull request."

  defp note(_repo_or_agent),
    do:
      "The whole cost of each session with an event in this range, so it can differ from the spend above."

  defp how_text("person"),
    do:
      "The rows are in name order until you pick a column. Unassigned is the spend of sessions without a person, such as OpenCode sessions."

  defp how_text("model"),
    do:
      "Codex sends no cost. Geared estimates it from tokens and list prices. A model without a list price shows \"not priced\" and stays out of the spend. Unassigned is the spend without a model."

  defp how_text("team"), do: "Unassigned is the spend of the sessions without a team."

  defp how_text("issue"),
    do:
      "Issue keys come from the title, body and branch of each agent pull request: ENG-123 style keys, and #123 or owner/repo#123. The cost of a session is split evenly across the issue keys of its pull requests."

  defp how_text(_repo_or_agent),
    do:
      "The cost of a session includes its requests before the range. The repository of a session comes from its commits and pull requests. A session without them takes the repository where it started. The cost of a session is split evenly across its repositories. Only repositories with a GitHub remote show here. Unassigned is the cost of the sessions without a repository or an agent."

  attr :seats, :list, required: true
  attr :access, :map, required: true
  attr :range, :map, required: true

  defp seats(assigns) do
    ~H"""
    <table :if={@seats != []} class="w-full text-sm">
      <thead>
        <tr>
          <.th>Agent</.th>
          <.th numeric>Paid seats</.th>
          <.th numeric>Active, 30 days</.th>
          <.th numeric>In use</.th>
        </tr>
      </thead>
      <tbody class="text-xs">
        <tr :for={s <- @seats} id={"seats-#{s.agent}"} class="border-t border-border">
          <td class="py-2.5 pr-4 text-sm">{agent_label(s.agent)}</td>
          <td class="py-2.5 pr-4 text-right tabular-nums">{s.seats}</td>
          <td class="py-2.5 pr-4 text-right tabular-nums">{s.active}</td>
          <td class={["py-2.5 text-right tabular-nums", s.active < s.seats && "text-warning"]}>
            {round(s.active / s.seats * 100)}%
          </td>
        </tr>
      </tbody>
    </table>
    <details :if={@seats != [] and @access.visible == :all} id="idle-seats" class="mt-3 text-sm">
      <summary class="cursor-pointer text-xs text-muted-foreground hover:text-foreground">
        No session in 30 days
      </summary>
      <ul class="mt-2 divide-y divide-border">
        <li
          :for={{agent, i} <- for(s <- @seats, i <- s.idle, do: {s.agent, i})}
          id={"idle-#{agent}-#{i.person}"}
          class="flex items-center gap-2 py-2"
        >
          <.link
            navigate={~p"/people/#{i.person}?#{DateRange.query(@range)}"}
            class="flex-1 truncate hover:text-accent-ink"
          >
            {i.person}
          </.link>
          <span class="text-muted-foreground">{agent_label(agent)}</span>
          <span class="w-24 text-right text-xs text-muted-foreground">{ago(i.last)}</span>
        </li>
      </ul>
      <.empty :if={Enum.all?(@seats, &(&1.idle == []))}>
        Everyone who used an agent in the {DateRange.trailing(@range, "90 days")} also used it in the {DateRange.trailing(
          @range,
          "30 days"
        )}.
      </.empty>
    </details>
    <.empty :if={@seats == []}>
      No paid seats yet. An admin enters them on the settings page.
    </.empty>
    <.how id="seats-how">
      <p>
        Seats are for the whole organization. Active people follow the team filter. Geared does not know who holds a seat, so the list shows the people who last used an agent 30 to 90 days ago. Only admins and leads see the list. OpenCode sends no person, so it shows no active people.
      </p>
    </.how>
    """
  end

  attr :burn, :map, required: true
  attr :agent, :string, required: true

  defp burn_up(assigns) do
    ~H"""
    <p id="burn-summary" class="mb-3 text-sm">
      <span class="font-semibold tabular-nums">{usd(@burn.spent)}</span>
      spent in {Calendar.strftime(@burn.today, "%B")}{budget_share(@burn)}.
      <span :if={@burn.forecast}>
        Forecast for {Calendar.strftime(@burn.last_day, "%b %-d")}:
        <span class="font-semibold tabular-nums">{usd(@burn.forecast.end)}</span>
        (80% range {usd(@burn.forecast.low)} to {usd(@burn.forecast.high)}).
      </span>
    </p>
    <p :if={!@burn.budget or @agent} id="burn-budget" class="-mt-2 mb-3 text-sm text-muted-foreground">
      <span :if={!@burn.budget}>
        No budget for this view. <.link navigate={~p"/settings"} class="underline">Set one</.link>.
      </span>
      <span :if={@agent}>All agents, because the budget covers all agents.</span>
    </p>
    <CostViz.burnup id="burn" burn={@burn} />
    <p :if={@burn.forecast} id="burn-basis" class="mt-2 text-sm">
      From the last {@burn.forecast.weeks} weeks: a typical week costs <span class="font-semibold tabular-nums">{usd(@burn.forecast.week)}</span>, from {usd(
        @burn.forecast.week_low
      )} to {usd(@burn.forecast.week_high)}.
    </p>
    <p :if={!@burn.forecast} id="burn-thin" class="mt-2 text-sm text-muted-foreground">
      Forecast needs {Analytics.Burn.min_weeks()} weeks of data. It has {days(@burn.history_days)}.
    </p>
    <dl
      id="burn-outlook"
      class="mt-4 grid gap-y-2 border-t border-border pt-3 text-sm"
    >
      <div :for={{key, label} <- outlook_rows(@burn.outlook)} id={"outlook-#{key}"}>
        <dt class="text-xs text-muted-foreground">{label}</dt>
        <dd :if={@burn.outlook[:weeks]} class="mt-0.5">
          <span class="font-semibold tabular-nums">{usd(@burn.outlook[key].total)}</span>
          <span class="text-muted-foreground">
            from {usd(@burn.outlook[key].low)} to {usd(@burn.outlook[key].high)}
          </span>
        </dd>
        <dd :if={@burn.outlook[:needs]} class="mt-0.5 text-muted-foreground">
          The forecast needs {more_weeks(@burn.outlook.needs)} of data.
        </dd>
      </div>
    </dl>
    <.how id="burn-how" summary="How is the forecast made?">
      <p>
        Geared builds the rest of this month 1,000 times from whole weeks of the last {if @burn.forecast,
          do: @burn.forecast.weeks,
          else: 8} weeks. The dashed line is the median, and the band holds 80% of the results. Next month and next quarter use a straight line through the last {Analytics.Burn.line_min()} to 12 weekly totals. Their band comes from the spread of the weeks around the line.
      </p>
      <p :if={@burn.region}>Public holidays of {@burn.region} count as holidays.</p>
      <p :if={!@burn.region}>
        Public holidays count as normal days. <.link navigate={~p"/settings"} class="underline">Set a holiday region</.link>.
      </p>
    </.how>
    """
  end

  attr :budgets, :list, required: true

  defp budget_months(assigns) do
    ~H"""
    <p :if={@budgets == []} id="budget-months-none" class="text-sm text-muted-foreground">
      This view has no budget. <.link navigate={~p"/settings"} class="underline">Set one</.link>.
    </p>
    <div :for={b <- @budgets} id={"budget-months-#{b.team || "all"}"} class="mb-5 last:mb-0">
      <h3 class="mb-2 text-sm font-medium">
        {b.team || "All spend"}
        <span :if={b.kept_since} class="ml-1 text-xs font-normal text-muted-foreground">
          Budget changes kept from {Calendar.strftime(b.kept_since, "%-d %B %Y")}
        </span>
      </h3>
      <div class="overflow-x-auto">
        <table class="w-full text-sm">
          <thead>
            <tr>
              <.th>Month</.th>
              <.th numeric>Budget</.th>
              <.th numeric>Actual</.th>
              <.th numeric>Difference</.th>
              <.th numeric>Forecast</.th>
            </tr>
          </thead>
          <tbody class="text-xs">
            <tr
              :for={m <- b.months}
              id={"budget-month-#{b.team || "all"}-#{m.month}"}
              class="border-t border-border"
            >
              <td class="py-2 pr-4">{m.month}</td>
              <td class="py-2 pr-4 text-right tabular-nums">
                {if m.budget, do: usd(m.budget), else: "–"}<span
                  :if={m.budget && m.assumed}
                  class="text-muted-foreground"
                  title="Before the first budget change that Geared kept"
                >*</span>
              </td>
              <td class="py-2 pr-4 text-right tabular-nums">{usd(m.actual)}</td>
              <td class={[
                "py-2 pr-4 text-right tabular-nums",
                m.difference && m.difference > 0 && "text-destructive"
              ]}>
                {difference(m.difference)}
              </td>
              <td class="py-2 text-right tabular-nums">
                {if m[:forecast], do: usd(m.forecast.end), else: "–"}
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    <.how :if={@budgets != []} id="budget-months-how">
      <p>
        Actual is the spend of all model requests in the calendar month, at API list price, as for the budget alerts. Difference is actual minus budget. The forecast is for the end of the current month. The table starts at the first month with data. Geared keeps each budget change from the date under the team name. A month before that date uses the first budget that Geared kept, with a *.
      </p>
    </.how>
    """
  end

  defp difference(nil), do: "–"
  defp difference(d) when d > 0, do: "#{usd(d)} over"
  defp difference(d), do: "#{usd(-d)} under"

  # The budget months of the teams of the view, with the forecast of the
  # current month (`Analytics.Burn`) on the newest month.
  defp budgets(filters, now) do
    for b <- Geared.Notify.budget_months(filters.teams, now) do
      teams = if b.team, do: [b.team], else: :all
      forecast = Analytics.Burn.burn(%{filters | teams: teams}, now).forecast
      [current | past] = b.months
      %{b | months: [Map.put(current, :forecast, forecast) | past]}
    end
  end

  defp outlook_rows(%{month: m, quarter: q}),
    do: [
      month: "Next month, #{Calendar.strftime(m.first, "%B")}",
      quarter:
        "Next quarter, #{Calendar.strftime(q.first, "%B")} to #{Calendar.strftime(q.last, "%B %Y")}"
    ]

  defp outlook_rows(_needs), do: [month: "Next month", quarter: "Next quarter"]

  defp days(1), do: "1 day"
  defp days(n), do: "#{n} days"

  defp more_weeks(1), do: "1 more week"
  defp more_weeks(n), do: "#{n} more weeks"

  defp budget_share(%{budget: nil}), do: ""

  defp budget_share(burn),
    do: " of the #{usd(burn.budget)} budget, #{round(burn.spent / burn.budget * 100)}%"

  defp blank(v) when v in [nil, ""], do: nil
  defp blank(v), do: v

  defp bucket_label(%NaiveDateTime{} = t, "hour"), do: "#{t.hour}h"
  defp bucket_label(%NaiveDateTime{} = t, _), do: Calendar.strftime(t, "%b %-d")
end
