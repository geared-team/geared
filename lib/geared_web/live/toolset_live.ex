defmodule GearedWeb.ToolsetLive do
  @moduledoc """
  The toolset page answers one question: which skills, MCP servers and
  tools help, fail or cost too much? It has the page anatomy of
  `docs/vision.md`:

  1. The question as the title.
  2. The answer (`answer/2`): the tool with the most failures and its
     base, and the failure rate of all tools against the period before,
     from `Geared.Analytics.tool_results/1`. One freshness line.
  3. A kind switch (`kind`: `tool`, `mcp` or `skill`) and the charts of
     the kind: the most failures and the highest cost, or for skills the
     people who installed and ran each skill and the highest cost. For
     tools, the most failures card starts with the tool errors: the failed
     calls of all tools and the API errors, as the spend page showed them.
     For skills, a third card has the Skill tool loads and the size of
     each skill text in the context, as the context page showed them.
  4. The tool failure findings (`Geared.Analytics.Trim.tool_failures/2`).
  5. One `GearedWeb.Table` of the kind, with export and drill links. A
     call count opens its sessions, and a failure count opens
     `/tool-failures` with the same filters.

  The skills also have the comparison of the sessions with and without
  each skill, in a card of its own, so that it can move to another page.

  Tools and MCP servers come from `Geared.Analytics.Mcp`, skills from
  `Geared.Analytics.Skills`. `/mcp` and `/skills` redirect here
  (`GearedWeb.ToolsetController`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Mcp, Skills, Trim}
  alias GearedWeb.{Leverage, Metrics, PeopleViz, Table}

  @kinds [{"tool", "Tools"}, {"mcp", "MCP servers"}, {"skill", "Skills"}]
  @chart_rows 8

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @doc "The kind of the URL: `tool` (the default), `mcp` or `skill`."
  def kind(params), do: if(params["kind"] in ["mcp", "skill"], do: params["kind"], else: "tool")

  @doc "The columns of the table of `kind` and of its CSV export."
  def columns("skill") do
    [
      %{key: "skill", label: "Skill", numeric: false, csv: & &1.name},
      %{key: "installed", label: "People who installed it", numeric: true, csv: & &1.installed},
      %{key: "used", label: "People who ran it", numeric: true, csv: & &1.used},
      %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
      %{key: "runs", label: "Runs", numeric: true, csv: & &1.runs},
      %{key: "cost", label: "#{Metrics.name(:skill_cost)}, USD", numeric: true, csv: & &1.cost},
      %{key: "per_run", label: "Cost per run, USD", numeric: true, csv: & &1.per_run},
      %{key: "last_used", label: "Last run", numeric: true, csv: & &1.last_used}
    ]
  end

  def columns(kind) do
    names =
      if kind == "mcp",
        do: [
          %{key: "server", label: "MCP server", numeric: false, csv: & &1.server},
          %{key: "tools", label: "Tools", numeric: true, csv: & &1.tools}
        ],
        else: [
          %{key: "tool", label: "Tool", numeric: false, csv: & &1.tool},
          %{key: "server", label: "MCP server", numeric: false, csv: & &1.server}
        ]

    names ++
      [
        %{key: "calls", label: Metrics.name(:tool_calls), numeric: true, csv: & &1.calls},
        %{key: "failures", label: "Failures", numeric: true, csv: & &1.failures},
        %{
          key: "rate",
          label: Metrics.name(:tool_failure_rate),
          numeric: true,
          csv: &rate/1,
          sort: &rate/1
        },
        %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
        %{key: "people", label: "People", numeric: true, csv: & &1.people},
        %{key: "cost", label: "#{Metrics.name(:result_cost)}, USD", numeric: true, csv: & &1.cost}
      ]
  end

  @doc "All rows of the table of the kind of `params`, for the CSV export."
  def export(range, access, params) do
    kind = kind(params)
    %{rows: rows} = rows(kind, DateRange.filters(range, access))
    {:ok, "toolset-#{kind}", columns(kind), Table.sort(rows, table(kind, params), columns(kind))}
  end

  defp table("skill", params), do: Table.params(params, columns("skill"), {"used", "desc"})
  defp table(kind, params), do: Table.params(params, columns(kind), {"calls", "desc"})

  # The rows of a kind, and the report that they come from.
  defp rows("skill", filters) do
    [page, loads] =
      [&Skills.page/1, &Analytics.skills/1]
      |> Task.async_stream(& &1.(filters), timeout: :infinity)
      |> Enum.map(fn {:ok, result} -> result end)

    cost = Map.new(page.aggregates.cost, &{&1.skill, &1})

    rows =
      for s <- page.aggregates.skills, c = cost[s.name] do
        %{
          name: s.name,
          installed: s.installed,
          used: s.used,
          sessions: s.sessions,
          runs: c.loads,
          cost: if(c.spend || c.overhead, do: c.total),
          per_run: c.per_load,
          last_used: s.last_used,
          verdict: c.verdict
        }
      end

    %{rows: rows, skills: page, loads: loads}
  end

  defp rows(kind, filters) do
    page = Mcp.page(filters)
    %{rows: if(kind == "mcp", do: page.servers, else: page.tools), tools: page}
  end

  defp rate(%{calls: 0}), do: nil
  defp rate(row), do: row.failures / row.calls

  @doc """
  The answer of the page, from the tool results of the window (`now`,
  sorted by failures) and of the period before (`before`, nil when the
  data does not cover it): the tool with the most failures with its base,
  and the failures of all tools.
  """
  def answer(now, before) do
    calls = Enum.sum_by(now, & &1.calls)
    failures = Enum.sum_by(now, & &1.failures)
    top = Enum.max_by(now, &{&1.failures, &1.calls}, fn -> nil end)

    cond do
      calls == 0 ->
        "No agent reported a tool call in this period."

      failures == 0 ->
        "No tool call failed in this period: 0 of #{calls(calls)}."

      true ->
        "#{tool_name(top.tool)} had the most failures: #{Table.count(top.failures)} of #{calls(top.calls)} (#{Metrics.format(:tool_failure_rate, rate(top))}). " <>
          "All tools: #{Table.count(failures)} of #{calls(calls)} failed (#{Metrics.format(:tool_failure_rate, failures / calls)})#{before(before)}."
    end
  end

  defp before(nil), do: ""

  defp before(rows) do
    calls = Enum.sum_by(rows, & &1.calls)

    if calls > 0,
      do:
        ", against #{Metrics.format(:tool_failure_rate, Enum.sum_by(rows, & &1.failures) / calls)} in the period before",
      else: ""
  end

  defp calls(1), do: "1 call"
  defp calls(n), do: "#{Table.count(n)} calls"

  # The name of a tool in a sentence.
  defp tool_name(tool) do
    case Mcp.parse(tool) do
      {server, name} -> "#{name} of the MCP server #{server}"
      :unnamed -> "MCP tools without a name"
      nil -> tool || "A tool without a name"
    end
  end

  @impl true
  def handle_params(params, _uri, socket) do
    authorize(socket, params, :team, &load(&1, params))
  end

  @impl true
  def handle_info({:ingested, _}, socket),
    do: {:noreply, load(socket, socket.assigns.range.query)}

  defp load(socket, params) do
    range = socket.assigns.range
    filters = DateRange.filters(range, socket.assigns.access)
    kind = kind(params)
    previous = Analytics.previous_window(filters)

    data =
      Analytics.concurrently(%{
        now: fn -> Analytics.tool_results(filters) end,
        before: fn -> previous && Analytics.tool_results(previous) end,
        api_errors: fn -> kind == "tool" && Analytics.api_errors(filters) end,
        kind: fn -> rows(kind, filters) end
      })

    t = table(kind, params)
    {rows, t} = data.kind.rows |> Table.sort(t, columns(kind)) |> Table.slice(t)

    socket
    |> assign(
      kind: kind,
      kinds: @kinds,
      answer: answer(data.now, data.before),
      tool_errors: %{
        calls: Enum.sum_by(data.now, & &1.calls),
        failures: Enum.sum_by(data.now, & &1.failures),
        api_errors: data.api_errors
      },
      findings:
        data.now
        |> Trim.tool_failures(filters)
        |> Enum.map(&Leverage.with_range(&1, DateRange.query(range))),
      rows: rows,
      table: t,
      columns: columns(kind)
    )
    |> assign_kind(kind, data.kind, filters)
  end

  defp assign_kind(socket, "skill", %{rows: rows, skills: page, loads: loads}, _filters) do
    by_cost = rows |> Enum.filter(&(&1.cost && &1.cost > 0)) |> Enum.sort_by(&(-&1.cost))
    a = page.aggregates

    assign(socket,
      a: a,
      installed: Enum.take(a.skills, @chart_rows),
      loads: loads,
      impact: Enum.filter(a.impact, &(&1.sessions > 0)),
      verdicts: Map.new(rows, &{&1.name, &1.verdict}),
      cost_bars:
        for r <- Enum.take(by_cost, @chart_rows) do
          %{
            key: dom(r.name),
            label: r.name,
            value: r.cost,
            text: Metrics.format(:skill_cost, r.cost),
            link:
              Filters.path(socket.assigns.range, socket.assigns.access, "/sessions",
                skill: r.name
              )
          }
        end,
      synced: GearedWeb.Freshness.pull_requests()
    )
  end

  defp assign_kind(socket, kind, %{rows: rows, tools: page}, filters) do
    %{range: range, access: access} = socket.assigns
    label = fn row -> if kind == "mcp", do: row.server, else: row_label(row) end

    failures =
      rows
      |> Enum.filter(&(&1.failures > 0))
      |> Enum.sort_by(&{-&1.failures, -&1.calls})
      |> Enum.take(@chart_rows)

    costs =
      rows
      |> Enum.filter(&(&1.cost && &1.cost > 0))
      |> Enum.sort_by(&(-&1.cost))
      |> Enum.take(@chart_rows)

    assign(socket,
      unnamed: page.unnamed,
      bucket: page.bucket,
      gap:
        if(kind == "mcp" and page.servers == [],
          do: Geared.Analytics.Health.gap(filters, :tool_details)
        ),
      failure_bars:
        for r <- failures do
          %{
            key: dom(r),
            label: label.(r),
            value: r.failures,
            text:
              "#{Table.count(r.failures)} of #{calls(r.calls)} (#{Metrics.format(:tool_failure_rate, rate(r))})",
            link: Filters.path(range, access, "/tool-failures", dim(r))
          }
        end,
      cost_bars:
        for r <- costs do
          %{
            key: dom(r),
            label: label.(r),
            value: r.cost,
            text: Metrics.format(:result_cost, r.cost),
            link: Filters.path(range, access, "/sessions", dim(r))
          }
        end
    )
  end

  @impl true
  def render(%{loaded: false} = assigns), do: Layouts.loading(assigns)

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} range={@range}>
      <.page_header eyebrow="Toolset">
        Which skills, MCP servers and tools help, fail or cost too much?
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="answer" class="space-y-2">
        <p id="toolset-answer" class="max-w-4xl text-lg font-medium leading-snug text-balance">
          {@answer}
        </p>
        <div
          id="freshness"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
        >
          <span>{DateRange.label(@range)}</span>
          <GearedWeb.Freshness.events_line
            :if={@range.data_until}
            id="toolset-data-until"
            data={@range.data_until}
          />
        </div>
      </section>

      <nav id="kind-switch" aria-label="Kind">
        <.pill_group>
          <.link
            :for={{kind, label} <- @kinds}
            id={"kind-#{kind}"}
            patch={Table.with_query(@range, kind: kind, sort: nil, dir: nil, page: nil)}
            aria-current={kind == @kind && "page"}
            class="rounded-lg px-3 py-1.5 text-xs font-semibold uppercase tracking-[0.08em] text-muted-foreground transition hover:bg-muted hover:text-foreground aria-[current=page]:bg-primary aria-[current=page]:text-primary-foreground aria-[current=page]:shadow-primary"
          >
            {label}
          </.link>
        </.pill_group>
      </nav>

      <div class="grid gap-3 lg:grid-cols-2">
        <.card :if={@kind == "skill"} id="skills-installed" title="Installed and run">
          <.installed skills={@installed} link={sessions_link(@range, @access)} />
        </.card>
        <.card :if={@kind != "skill"} id="most-failures" title="Most failures">
          <p :if={@kind == "tool"} id="tool-errors" class="mb-3 text-sm text-muted-foreground">
            {Table.count(@tool_errors.failures)} failed of {calls(@tool_errors.calls)} ({Metrics.format(
              :tool_failure_rate,
              if(@tool_errors.calls > 0, do: @tool_errors.failures / @tool_errors.calls)
            )}). {int(@tool_errors.api_errors)} API errors.
          </p>
          <.bars id="failure-bars" bars={@failure_bars} empty="No failed tool call in this period." />
          <p class="mt-3 text-xs text-muted-foreground">
            The failed calls of each {if @kind == "mcp", do: "MCP server", else: "tool"}, of all its calls. A bar opens the error kinds of the failures.
          </p>
        </.card>
        <.card id="highest-cost" title="Highest cost">
          <.bars
            id="cost-bars"
            bars={@cost_bars}
            empty={
              if @kind == "skill",
                do: "No skill with a known cost in this period.",
                else: "No tool with a known result size in this period."
            }
          />
          <p class="mt-3 text-xs text-muted-foreground">
            {if @kind == "skill",
              do: Metrics.label(:skill_cost),
              else: Metrics.label(:result_cost)}. A bar opens the sessions.
          </p>
        </.card>
        <.card :if={@kind == "skill"} id="skill-loads" title="Skill text in the context">
          <.loads loads={@loads} />
        </.card>
      </div>

      <Leverage.trim :if={@findings != []} findings={@findings} title="What to change" />

      <.card id="toolset" title={table_title(@kind, @table.total)}>
        <div :if={@rows != []} class="mb-3">
          <Table.tools for="toolset-table" export="toolset" range={@range} total={@table.total} />
        </div>
        <.tool_table
          :if={@rows != [] and @kind != "skill"}
          id="toolset-table"
          kind={@kind}
          rows={@rows}
          range={@range}
          access={@access}
          bucket={@bucket}
          table={@table}
          columns={@columns}
        />
        <.skill_table
          :if={@rows != [] and @kind == "skill"}
          id="toolset-table"
          rows={@rows}
          range={@range}
          access={@access}
          table={@table}
          columns={@columns}
        />
        <Table.pager :if={@rows != []} id="toolset-pager" table={@table} range={@range} />
        <.empty :if={@rows == []}>{empty_text(@kind)}</.empty>
        <.tool_notes
          :if={@kind != "skill"}
          kind={@kind}
          unnamed={@unnamed}
          gap={@gap}
          bucket={@bucket}
        />
        <.skill_notes :if={@kind == "skill"} a={@a} />
      </.card>

      <.card
        :if={@kind == "skill"}
        id="skills-impact"
        title="Sessions with the skill against other sessions"
        synced={@synced}
      >
        <.impact rows={@impact} verdicts={@verdicts} link={sessions_link(@range, @access)} />
      </.card>
    </Layouts.app>
    """
  end

  defp table_title("skill", n), do: "#{Table.count(n)} #{if n == 1, do: "skill", else: "skills"}"

  defp table_title("mcp", n),
    do: "#{Table.count(n)} MCP #{if n == 1, do: "server", else: "servers"}"

  defp table_title(_kind, n), do: "#{Table.count(n)} #{if n == 1, do: "tool", else: "tools"}"

  defp empty_text("skill"), do: "No installed skill and no skill run in this period."
  defp empty_text("mcp"), do: "No MCP call with a server name in this period."
  defp empty_text(_kind), do: "No tool call in this period."

  # The link of a skill to its sessions.
  defp sessions_link(range, access), do: &Filters.path(range, access, "/sessions", skill: &1)

  # A tool with its MCP server, for a chart label.
  defp row_label(%{server: nil, tool: tool}), do: tool
  defp row_label(%{server: server, tool: tool}), do: "#{tool} (#{server})"

  defp dom(name) when is_binary(name), do: String.replace(name, ~r/[^\w-]/, "-")
  defp dom(row), do: dom(row.name || row.server)

  defp dim(%{name: nil, server: server}), do: [mcp_server: server]
  defp dim(%{name: name}), do: [tool: name]

  defp bucket(1), do: "day"
  defp bucket(7), do: "week"
  defp bucket(days), do: "#{div(days, 7)} weeks"

  ## Charts

  attr :id, :string, required: true
  attr :bars, :list, required: true, doc: "`%{key, label, value, text, link}`, the largest first"
  attr :empty, :string, required: true

  # One bar for each row, from 0 to the largest value. The label opens the
  # rows behind the bar.
  defp bars(assigns) do
    assigns = assign(assigns, max: assigns.bars |> Enum.map(& &1.value) |> Enum.max(fn -> 1 end))

    ~H"""
    <ul :if={@bars != []} id={@id} class="space-y-2.5 text-xs">
      <li :for={b <- @bars} id={"#{@id}-#{b.key}"}>
        <div class="flex items-baseline justify-between gap-2">
          <.link
            navigate={b.link}
            class="truncate font-medium underline decoration-border underline-offset-2 hover:text-accent-ink"
          >
            {b.label}
          </.link>
          <span class="shrink-0 tabular-nums text-muted-foreground">{b.text}</span>
        </div>
        <div class="mt-1 h-2">
          <div
            class="h-2 rounded-r"
            style={"width: #{Float.round(b.value / @max * 100, 1)}%; background: var(--chart-1)"}
          />
        </div>
      </li>
    </ul>
    <.empty :if={@bars == []}>{@empty}</.empty>
    """
  end

  attr :skills, :list, required: true
  attr :link, :any, required: true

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
        <span class="inline-block h-2 w-3 rounded-sm" style="background: var(--chart-1)" />Ran it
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
          <.bar value={s.used} max={@max} color="var(--chart-1)" label="ran it" />
        </div>
        <.link
          :if={s.sessions > 0}
          id={"skill-sessions-#{s.name}"}
          navigate={@link.(s.name)}
          class="mt-1 inline-block text-accent-ink hover:underline"
        >
          {sessions_text(s.sessions)}
        </.link>
      </li>
    </ul>
    <.empty :if={@skills == []}>No installed skill and no skill run in this period.</.empty>
    <p class="mt-3 text-xs text-muted-foreground">
      The people who have the skill installed, and the people who ran it in the period. The link opens the sessions that ran the skill. The table has all skills.
    </p>
    """
  end

  attr :loads, :list, required: true

  # The Skill tool loads of each skill and the size of the skill text that
  # each load adds to the context (`Geared.Analytics.Context.skills/1`).
  defp loads(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id="skill-loads-table" class="w-full text-sm">
        <thead>
          <tr>
            <.th>Skill</.th>
            <.th numeric>Loads</.th>
            <.th numeric>Sessions</.th>
            <.th numeric>Tokens per load</.th>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={s <- @loads}
            id={"skill-loads-#{dom(s.skill || "unnamed")}"}
            class="border-t border-border"
          >
            <td class="py-2.5 pr-4 text-sm">{s.skill || "skill with no name in the data"}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{s.loads}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{s.sessions}</td>
            <td class="py-2.5 text-right tabular-nums">{compact(s.tokens_per_load)}</td>
          </tr>
        </tbody>
      </table>
    </div>
    <.empty :if={@loads == []}>No skill loads in this period.</.empty>
    <p class="mt-3 text-xs text-muted-foreground">
      A loaded skill stays in the context, so every later request of the session reads it again.
    </p>
    <.how id="skill-loads-how">
      <p>
        A load is a call of the Skill tool. The skill name needs OTEL_LOG_TOOL_DETAILS=1. The table above counts runs, which also include slash commands, so its numbers can be higher.
      </p>
    </.how>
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

  ## Tables

  attr :id, :string, required: true
  attr :kind, :string, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :bucket, :integer, required: true
  attr :table, Table, required: true
  attr :columns, :list, required: true

  defp tool_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} class="w-full min-w-[860px] text-sm">
        <thead>
          <tr>
            <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
            <.th>Trend</.th>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @rows}
            id={"#{@id}-#{dom(row)}"}
            class="border-t border-border transition-colors hover:bg-muted"
          >
            <%= if @kind == "mcp" do %>
              <td class="py-2.5 pr-4 font-medium">{row.server}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{row.tools}</td>
            <% else %>
              <td class="py-2.5 pr-4 font-medium">{row.tool}</td>
              <td class="py-2.5 pr-4 text-muted-foreground">{row.server || "–"}</td>
            <% end %>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                id={"#{@id}-#{dom(row)}-calls"}
                navigate={Filters.path(@range, @access, "/sessions", dim(row))}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.calls)}
              </.link>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                :if={row.failures > 0}
                id={"#{@id}-#{dom(row)}-failures"}
                navigate={Filters.path(@range, @access, "/tool-failures", dim(row))}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.failures)}
              </.link>
              <span :if={row.failures == 0}>0</span>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {Metrics.format(:tool_failure_rate, rate(row))}
              <.low_confidence
                :if={Metrics.low_confidence?(row.calls)}
                id={"#{@id}-#{dom(row)}-low-confidence"}
                class="block"
                n={row.calls}
                unit="calls"
              />
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.sessions)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.people)}</td>
            <td class={["py-2.5 pr-4 text-right tabular-nums", !row.cost && "text-muted-foreground"]}>
              <%= cond do %>
                <% row.cost -> %>
                  {Metrics.format(:result_cost, row.cost)}
                <% row.tokens -> %>
                  <span title="No model of these sessions has a list price.">No price</span>
                <% true -> %>
                  Not collected
              <% end %>
            </td>
            <td class="py-2.5">
              <PeopleViz.sparkline
                id={"#{@id}-#{dom(row)}-trend"}
                weeks={row.trend}
                max={Enum.max(row.trend, fn -> 0 end)}
                label={"Calls per #{bucket(@bucket)}"}
              />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :table, Table, required: true
  attr :columns, :list, required: true

  defp skill_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} class="w-full min-w-[860px] text-sm">
        <thead>
          <tr>
            <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @rows}
            id={"#{@id}-#{dom(row.name)}"}
            class="border-t border-border transition-colors hover:bg-muted"
          >
            <td class="py-2.5 pr-4 font-medium">{row.name}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.installed)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {Table.count(row.used)}
              <span
                :if={row.installed > 0 and row.used == 0}
                id={"#{@id}-#{dom(row.name)}-unused"}
                class="ml-1 rounded bg-warning/15 px-1.5 py-0.5 text-warning"
              >
                Not used
              </span>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                :if={row.sessions > 0}
                id={"#{@id}-#{dom(row.name)}-sessions"}
                navigate={Filters.path(@range, @access, "/sessions", skill: row.name)}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.sessions)}
              </.link>
              <span :if={row.sessions == 0}>0</span>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.runs)}</td>
            <td
              id={"#{@id}-#{dom(row.name)}-cost"}
              class={["py-2.5 pr-4 text-right tabular-nums", !row.cost && "text-muted-foreground"]}
            >
              <%= if row.cost do %>
                {Metrics.format(:skill_cost, row.cost)}
              <% else %>
                <span title="Older clients do not send the length of the skill text.">
                  Not collected
                </span>
              <% end %>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {Metrics.format(:skill_cost, row.per_run)}
            </td>
            <td class="py-2.5 text-right text-muted-foreground">
              {if row.last_used, do: ago(row.last_used), else: "never"}
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :kind, :string, required: true
  attr :unnamed, :map, required: true
  attr :gap, :any, required: true
  attr :bucket, :integer, required: true

  defp tool_notes(assigns) do
    ~H"""
    <GearedWeb.HealthLive.gap id="mcp-gap" signal={:tool_details} gap={@gap} />
    <p :if={@unnamed.calls > 0} id="mcp-unnamed" class="mt-3 text-xs text-muted-foreground">
      {count(@unnamed.calls, "MCP call")} in {count(@unnamed.sessions, "session")} {if @unnamed.calls ==
                                                                                         1,
                                                                                       do: "has",
                                                                                       else: "have"} no server name. Claude Code sends the names only with OTEL_LOG_TOOL_DETAILS=1.
      <.link id="mcp-health" navigate={~p"/health"} class="underline hover:text-foreground">
        Health shows who does not send the tool details.
      </.link>
    </p>
    <p class="mt-3 text-xs text-muted-foreground">
      {Metrics.label(:tool_failure_rate)}. A rate from fewer than {Metrics.low_confidence_events()} calls has the low confidence label. {Metrics.label(
        :result_cost
      )}. "Not collected": no call sent a result size. The trend shows the calls of each {bucket(
        @bucket
      )} of the range, oldest first.
    </p>
    """
  end

  attr :a, :map, required: true

  defp skill_notes(assigns) do
    ~H"""
    <p id="skills-coverage" class="mt-3 text-xs text-muted-foreground">
      {@a.reporting} of {@a.active} active people sent a list of installed skills. Only they count as installed.
      <.link
        :if={@a.reporting < @a.active}
        id="skills-health"
        navigate={~p"/health"}
        class="underline hover:text-foreground"
      >Health shows who does not send the skill list.</.link>
      <span :if={@a.unnamed > 0} id="skills-unnamed">
        {@a.unnamed} sessions ran a skill without a name. Set OTEL_LOG_TOOL_DETAILS=1 to get the names.
      </span>
    </p>
    <p class="mt-2 text-xs text-muted-foreground">
      A run is a run of the skill, by the Skill tool or by a slash command. {Metrics.label(
        :skill_cost
      )}. The size of the skill text comes from the Geared client, with {Analytics.Context.bytes_per_token()} bytes for each token. Cost per run is the skill cost divided by the runs. The last run is from the {Skills.weeks()} weeks before the end of the range.
    </p>
    """
  end

  defp count(1, noun), do: "1 #{noun}"
  defp count(n, noun), do: "#{Table.count(n)} #{noun}s"

  ## Impact

  @metrics [
    {:leverage, :leverage, "Higher is better."},
    {:cost, :cost_per_change, "Lower is better."},
    {:slip, :escape_rate, "Lower is better."}
  ]

  attr :rows, :list, required: true
  attr :verdicts, :map, required: true
  attr :link, :any, required: true

  defp impact(assigns) do
    assigns = assign(assigns, metrics: @metrics)

    ~H"""
    <div :if={@rows != []} class="overflow-x-auto">
      <table id="impact" class="w-full min-w-[640px] text-xs">
        <thead>
          <tr>
            <.th>Skill</.th>
            <.th numeric>Sessions</.th>
            <.th :for={{_key, metric, hint} <- @metrics}>
              {Metrics.name(metric)}
              <span class="block font-normal normal-case tracking-normal">{hint}</span>
            </.th>
            <.th>Verdict</.th>
          </tr>
        </thead>
        <tbody>
          <tr :for={row <- @rows} class="border-t border-border">
            <td class="py-2 pr-4 font-medium">
              <.link navigate={@link.(row.skill)} class="hover:text-accent-ink hover:underline">
                {row.skill}
              </.link>
            </td>
            <td class="py-2 pr-4 text-right tabular-nums">{row.sessions} / {row.comparable}</td>
            <td :for={{key, _metric, _hint} <- @metrics} class="py-2 pr-4">
              <.dot id={"impact-#{row.skill}-#{key}"} metric={key} value={Map.get(row, key)} />
            </td>
            <td class="py-2">
              <span
                id={"verdict-#{row.skill}"}
                class={[
                  "whitespace-nowrap rounded px-1.5 py-0.5",
                  verdict_class(@verdicts[row.skill])
                ]}
              >
                {verdict_label(@verdicts[row.skill])}
              </span>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <.empty :if={@rows == []}>No skill runs in this period.</.empty>
    <p class="mt-3 text-xs text-muted-foreground">
      Each dot is the difference from the interactive Claude Code sessions without the skill, with the same mix of teams, with a 90% band. The middle line is no difference. {Metrics.name(
        :leverage
      )} and {Metrics.name(:cost_per_change)} show the difference in percent, {Metrics.name(
        :escape_rate
      )} in percentage points. A difference needs {Skills.min_sessions()} sessions and {Skills.min_deliveries()} deliveries on each side. Sessions with a skill can have other tasks, so a difference is not a cause.
    </p>
    <p class="mt-2 text-xs text-muted-foreground">
      Loss: a band is fully on the bad side. Pays off: the band of {Metrics.name(:leverage)} or {Metrics.name(
        :cost_per_change
      )} is fully on the good side. No gain found: there are enough sessions, but no band shows a loss or a gain.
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

  defp verdict_label(:not_used), do: "Not used"
  defp verdict_label(:loss), do: "Loss"
  defp verdict_label(:pays_off), do: "Pays off"
  defp verdict_label(:no_gain), do: "No gain found"
  defp verdict_label(_too_few), do: "Too few sessions"

  defp verdict_class(:pays_off), do: "bg-success/15 text-success"
  defp verdict_class(v) when v in [:loss, :not_used], do: "bg-warning/15 text-warning"
  defp verdict_class(_verdict), do: "bg-muted text-muted-foreground"
end
