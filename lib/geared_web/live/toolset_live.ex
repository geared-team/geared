defmodule GearedWeb.ToolsetLive do
  @moduledoc """
  The toolset page answers one question: which skills, MCP servers and
  tools help, fail or cost too much? It has the page anatomy of
  `docs/vision.md`:

  1. The question as the title.
  2. The answer follows the kind. Tools (`answer/2`): the tool with the
     most failures and its base, and the failure rate of all tools against
     the period before, from `Geared.Analytics.tool_results/1`. MCP servers
     (`mcp_answer/1`): the server with the most failures, the server
     with the most failed connections, and the installed servers that
     nobody used. Skills
     (`skill_answer/1`): the skill with the most runs and the installed
     skills that did not run. Plugins (`plugin_answer/1`): the plugin
     with the most people who used it and the installed plugins that
     nobody used. One freshness line.
  3. A kind switch (`kind`: `tool`, `mcp`, `skill`, `plugin` or
     `subagent`) and the
     charts of the kind: the most failures and the highest cost, for
     subagents the most spend (`Geared.Analytics.Subagents`), or for skills the
     people who installed and ran each skill and the highest cost. For
     tools, the most failures card starts with the tool errors: the failed
     calls of all tools and the API errors, as the spend page showed them.
     For skills, a third card has the Skill tool loads and the size of
     each skill text in the context, as the context page showed them.
     Plugins have no charts.
  4. The findings of the kind only: the tool failures
     (`Geared.Analytics.Trim.tool_failures/2`) of the built-in tools on
     tools and of the MCP tools on MCP servers, and the installed skills,
     MCP servers or plugins that did not run
     (`Geared.Analytics.Trim.unused_toolset/3`) on their own tab. Home
     and the person page show the top findings of all pages.
  5. One `GearedWeb.Table` of the kind, with export and drill links. A
     call count opens its sessions, and a failure count opens
     `/tool-failures` with the same filters.

  The comparison of the sessions with and without each skill is on the
  practices page (`GearedWeb.PracticesLive`).

  Tools and MCP servers come from `Geared.Analytics.Mcp`, skills from
  `Geared.Analytics.Skills`, plugins from `Geared.Analytics.Plugins`. `/mcp` and `/skills` redirect here
  (`GearedWeb.ToolsetController`).
  """

  use GearedWeb, :live_view

  on_mount {GearedWeb.DateRange, "30d"}

  alias Geared.{Activity, Analytics}
  alias Geared.Analytics.{Mcp, Plugins, Skills, Subagents, Trim}
  alias GearedWeb.{Leverage, Metrics, PeopleViz, Table}

  @kinds [
    {"tool", "Tools"},
    {"mcp", "MCP servers"},
    {"skill", "Skills"},
    {"plugin", "Plugins"},
    {"subagent", "Subagents"}
  ]
  @chart_rows 8

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Geared.PubSub, Activity.topic())
    {:ok, socket}
  end

  @doc "The kind of the URL: `tool` (the default), `mcp`, `skill`, `plugin` or `subagent`."
  def kind(params),
    do:
      if(params["kind"] in ["mcp", "skill", "plugin", "subagent"],
        do: params["kind"],
        else: "tool"
      )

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

  def columns("plugin") do
    [
      %{key: "plugin", label: "Plugin", numeric: false, csv: & &1.name},
      %{key: "installed", label: "People who installed it", numeric: true, csv: & &1.installed},
      %{key: "used", label: "People who used it", numeric: true, csv: & &1.used},
      last_used_column()
    ]
  end

  def columns("subagent") do
    [
      %{key: "agent_type", label: "Subagent", numeric: false, csv: &subagent_name/1},
      %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions},
      %{key: "people", label: "People", numeric: true, csv: & &1.people},
      %{key: "runs", label: "Runs", numeric: true, csv: & &1.runs},
      %{key: "requests", label: "Requests", numeric: true, csv: & &1.requests},
      %{key: "cost", label: "Spend, USD", numeric: true, csv: & &1.cost},
      %{key: "share", label: "Share of session spend", numeric: true, csv: & &1.share},
      %{key: "per_run", label: "Cost per run, USD", numeric: true, csv: & &1.per_run},
      %{key: "tokens", label: "Tokens", numeric: true, csv: & &1.tokens},
      %{key: "cache_read", label: "Cache read share", numeric: true, csv: & &1.cache_read}
    ]
  end

  def columns("mcp") do
    [
      %{key: "server", label: "MCP server", numeric: false, csv: & &1.server},
      %{key: "tools", label: "Tools", numeric: true, csv: & &1.tools},
      %{key: "installed", label: "People who installed it", numeric: true, csv: & &1.installed},
      %{key: "people", label: "People who used it", numeric: true, csv: & &1.people},
      %{
        key: "connect_failures",
        label: "Failed to connect",
        numeric: true,
        csv: & &1.connect_failures
      }
    ] ++
      call_columns() ++
      [
        cost_column(),
        %{key: "context_cost", label: "Context cost, USD", numeric: true, csv: & &1.context_cost},
        last_used_column()
      ]
  end

  def columns(_kind) do
    [
      %{key: "tool", label: "Tool", numeric: false, csv: & &1.tool},
      %{key: "server", label: "MCP server", numeric: false, csv: & &1.server}
    ] ++
      call_columns() ++
      [
        %{key: "people", label: "People", numeric: true, csv: & &1.people},
        cost_column(),
        last_used_column()
      ]
  end

  defp last_used_column,
    do: %{key: "last_used", label: "Last used", numeric: true, csv: & &1.last_used}

  defp cost_column,
    do: %{key: "cost", label: "#{Metrics.name(:result_cost)}, USD", numeric: true, csv: & &1.cost}

  defp call_columns do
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
      %{key: "sessions", label: "Sessions", numeric: true, csv: & &1.sessions}
    ]
  end

  @doc "All rows of the table of the kind of `params`, for the CSV export."
  def export(range, access, params) do
    kind = kind(params)
    %{rows: rows} = rows(kind, DateRange.filters(range, access))
    {:ok, "toolset-#{kind}", columns(kind), Table.sort(rows, table(kind, params), columns(kind))}
  end

  defp table(kind, params) when kind in ["skill", "plugin"],
    do: Table.params(params, columns(kind), {"used", "desc"})

  defp table("subagent", params),
    do: Table.params(params, columns("subagent"), {"cost", "desc"})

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
          last_used: s.last_used
        }
      end

    %{rows: rows, skills: page, loads: loads}
  end

  defp rows("subagent", filters), do: %{rows: Subagents.rows(filters)}

  defp rows("plugin", filters) do
    page = Plugins.page(filters)
    %{rows: page.rows, plugins: page}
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

  @doc """
  The answer of the MCP servers tab, from the server rows of
  `Geared.Analytics.Mcp.page/1`: the server with the most failures with
  its base, the failures of all MCP servers, the server with the most
  failed connections, and the installed servers that nobody used.
  """
  def mcp_answer(servers) do
    text = "#{failures_answer(servers)}#{connect_answer(servers)}"

    case Enum.count(servers, &Mcp.unused?/1) do
      0 -> text
      1 -> "#{text} 1 installed MCP server was not used."
      n -> "#{text} #{Table.count(n)} installed MCP servers were not used."
    end
  end

  defp connect_answer(servers) do
    case Enum.max_by(servers, &{&1.connect_failures, &1.connect_people}, fn -> nil end) do
      %{connect_failures: n} = top when n > 0 ->
        " The MCP server #{top.server} failed to connect #{count(n, "time")} for #{count(top.connect_people, "person", "people")}."

      _ ->
        ""
    end
  end

  defp failures_answer(servers) do
    calls = Enum.sum_by(servers, & &1.calls)
    failures = Enum.sum_by(servers, & &1.failures)
    top = Enum.max_by(servers, &{&1.failures, &1.calls}, fn -> nil end)

    cond do
      calls == 0 ->
        "No MCP call with a server name in this period."

      failures == 0 ->
        "No MCP call failed in this period: 0 of #{calls(calls)}."

      true ->
        "The MCP server #{top.server} had the most failures: #{Table.count(top.failures)} of #{calls(top.calls)} (#{Metrics.format(:tool_failure_rate, rate(top))}). " <>
          "All MCP servers: #{Table.count(failures)} of #{calls(calls)} failed (#{Metrics.format(:tool_failure_rate, failures / calls)})."
    end
  end

  @doc """
  The answer of the skills tab, from the skill rows of the table: the
  skill with the most runs and its people, and the installed skills that
  nobody ran.
  """
  def skill_answer(skills) do
    top = skills |> Enum.filter(&(&1.runs > 0)) |> Enum.max_by(&{&1.runs, &1.used}, fn -> nil end)
    unused = Enum.count(skills, &(&1.installed > 0 and &1.used == 0))

    ran =
      if top,
        do:
          "#{top.name} ran the most: #{count(top.runs, "run")} by #{count(top.used, "person", "people")}.",
        else: "No skill ran in this period."

    cond do
      skills == [] -> "No installed skill and no skill run in this period."
      unused == 0 -> ran
      true -> "#{ran} #{count(unused, "installed skill")} did not run."
    end
  end

  @doc """
  The answer of the plugins tab, from the rows of
  `Geared.Analytics.Plugins.page/1`: the plugin with the most people who
  used it, and the installed plugins that nobody used.
  """
  def plugin_answer(rows) do
    top =
      rows |> Enum.filter(&(&1.used > 0)) |> Enum.max_by(&{&1.used, &1.installed}, fn -> nil end)

    unused = Enum.count(rows, &Plugins.unused?/1)

    used =
      if top,
        do:
          "#{top.name} has the most people who used it: #{count(top.used, "person", "people")}.",
        else: "No plugin use in this period."

    cond do
      rows == [] -> "No installed plugin and no plugin use in this period."
      unused == 0 -> used
      unused == 1 -> "#{used} 1 installed plugin was not used."
      true -> "#{used} #{Table.count(unused)} installed plugins were not used."
    end
  end

  @doc """
  The answer of the subagents tab, from the rows of
  `Geared.Analytics.Subagents.rows/1`: the type with the most spend, its
  share of the spend of its sessions, and its sessions.
  """
  def subagent_answer(rows) do
    case Enum.max_by(rows, &(&1.cost || 0.0), fn -> nil end) do
      %{cost: cost} = top when is_number(cost) and cost > 0 ->
        "#{subagent_name(top)} had the most spend: #{usd(cost)} in #{count(top.sessions, "session")}, #{percent(top.share)} of the spend of these sessions."

      _ ->
        "No subagent request with a cost in this period."
    end
  end

  @doc "The name of a subagent type in a sentence or a table."
  def subagent_name(%{agent_type: nil}), do: "Subagents without a type"
  def subagent_name(%{agent_type: type}), do: type

  defp percent(nil), do: "an unknown share"
  defp percent(share), do: "#{round(share * 100)}%"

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
        measures: fn -> if kind == "tool", do: Analytics.measures(filters), else: %{} end,
        kind: fn -> rows(kind, filters) end
      })

    unused =
      if kind in ["skill", "mcp", "plugin"],
        do: Trim.unused_toolset(filters, loaded(kind, data.kind), [kind])

    t = table(kind, params)
    {rows, t} = data.kind.rows |> Table.sort(t, columns(kind)) |> Table.slice(t)

    socket
    |> assign(
      kind: kind,
      kinds: @kinds,
      answer: kind_answer(kind, data),
      tool_errors: %{
        calls: Enum.sum_by(data.now, & &1.calls),
        failures: Enum.sum_by(data.now, & &1.failures),
        api_errors: data.api_errors
      },
      edits: %{
        accepted: data.measures["edits_accepted"] || 0,
        rejected: data.measures["edits_rejected"] || 0
      },
      findings:
        data.now
        |> tab_tools(kind)
        |> Trim.tool_failures(filters)
        |> Kernel.++(List.wrap(unused))
        |> Enum.map(&Leverage.with_range(&1, DateRange.query(range))),
      rows: rows,
      table: t,
      columns: columns(kind)
    )
    |> assign_kind(kind, data.kind, filters)
  end

  # The tool results of a tab: the built-in tools on tools, the MCP tools
  # (`mcp__<server>__<tool>`) on MCP servers, none on the other tabs.
  defp tab_tools(rows, "tool"), do: Enum.reject(rows, &mcp_tool?/1)
  defp tab_tools(rows, "mcp"), do: Enum.filter(rows, &mcp_tool?/1)
  defp tab_tools(_rows, _kind), do: []

  defp mcp_tool?(%{tool: tool}), do: is_binary(tool) and String.starts_with?(tool, "mcp__")

  # The parts of the unused finding (`Trim.unused_toolset/3`) that the
  # rows of the kind hold already.
  defp loaded("skill", %{skills: page}) do
    %{
      skills: page.aggregates.skills,
      overhead: for(c <- page.aggregates.cost, c.overhead, into: %{}, do: {c.skill, c.overhead})
    }
  end

  defp loaded("mcp", %{tools: page}) do
    %{
      servers: for(s <- page.servers, Mcp.unused?(s), do: s.server),
      server_costs: Map.new(page.servers, &{&1.server, &1.context_cost})
    }
  end

  defp loaded("plugin", %{plugins: page}), do: %{plugins: page.rows}

  # The answer follows the tab. It reads all rows of the kind, not the page of the table.
  defp kind_answer("skill", data), do: skill_answer(data.kind.rows)
  defp kind_answer("mcp", data), do: mcp_answer(data.kind.rows)
  defp kind_answer("plugin", data), do: plugin_answer(data.kind.rows)
  defp kind_answer("subagent", data), do: subagent_answer(data.kind.rows)
  defp kind_answer(_kind, data), do: answer(data.now, data.before)

  defp assign_kind(socket, "skill", %{rows: rows, skills: page, loads: loads}, filters) do
    by_cost = rows |> Enum.filter(&(&1.cost && &1.cost > 0)) |> Enum.sort_by(&(-&1.cost))
    a = page.aggregates

    socket
    # The coverage reads every event of the window, so it loads after the page.
    |> assign_async(:coverage, fn ->
      {:ok, %{coverage: Geared.Analytics.Health.coverage(filters, :skills)}}
    end)
    |> assign(
      a: a,
      installed: Enum.take(a.skills, @chart_rows),
      loads: loads,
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
        end
    )
  end

  defp assign_kind(socket, "plugin", %{plugins: page}, _filters),
    do: assign(socket, reporting: page.reporting)

  defp assign_kind(socket, "subagent", %{rows: rows}, _filters) do
    %{range: range, access: access} = socket.assigns

    assign(socket,
      cost_bars:
        for r <- rows |> Enum.filter(&(&1.cost && &1.cost > 0)) |> Enum.take(@chart_rows) do
          %{
            key: dom(r.agent_type || "none"),
            label: subagent_name(r),
            value: r.cost,
            text: usd(r.cost),
            link: Filters.path(range, access, "/sessions", subagent_dims(r))
          }
        end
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
      unnamed_connect_failures: page.unnamed_connect_failures,
      reporting: page.reporting,
      context_sessions: page.context_sessions,
      bucket: page.bucket,
      gap:
        if(kind == "mcp" and not Enum.any?(page.servers, &(&1.calls > 0)),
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
      <.page_header>
        Toolset
        <:line>Which skills, MCP servers and tools help, fail or cost too much?</:line>
      </.page_header>

      <Filters.bar range={@range} access={@access} teams={@known_teams} />

      <section id="answer" class="space-y-2">
        <p id="answer-text" class="max-w-4xl text-lg font-medium leading-snug text-balance">
          <GearedWeb.PageAnswer.no_data_since range={@range} />
          {@answer}
        </p>
        <div
          id="freshness"
          class="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted-foreground"
        >
          <span>{DateRange.label(@range)}</span>
          <GearedWeb.Freshness.events_line
            :if={GearedWeb.DateRange.events(@range)}
            id="toolset-data-until"
            data={GearedWeb.DateRange.events(@range)}
          />
        </div>
      </section>

      <GearedWeb.ChartLinks.explore section={:toolset} range={@range} access={@access} />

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

      <div :if={@kind != "plugin"} class="grid gap-3 lg:grid-cols-2">
        <.card :if={@kind == "skill"} id="skills-installed" title="Installed and run">
          <.installed skills={@installed} link={sessions_link(@range, @access)} />
        </.card>
        <.card :if={@kind in ["tool", "mcp"]} id="most-failures" title="Most failures">
          <p :if={@kind == "tool"} id="tool-errors" class="mb-3 text-sm text-muted-foreground">
            {Table.count(@tool_errors.failures)} failed of {calls(@tool_errors.calls)} ({Metrics.format(
              :tool_failure_rate,
              if(@tool_errors.calls > 0, do: @tool_errors.failures / @tool_errors.calls)
            )}). {int(@tool_errors.api_errors)} API errors.
          </p>
          <p :if={@kind == "tool"} id="edit-decisions" class="mb-3 text-sm text-muted-foreground">
            <%= if @edits.accepted + @edits.rejected > 0 do %>
              Edits: {int(@edits.accepted)} accepted and {int(@edits.rejected)} rejected by a person ({share_label(
                @edits.accepted,
                @edits.accepted + @edits.rejected
              )} accepted).
            <% else %>
              No edit decisions in this period.
            <% end %>
            Only Claude Code telemetry sends them.
          </p>
          <.bars id="failure-bars" bars={@failure_bars} empty="No failed tool call in this period." />
          <p class="mt-3 text-xs text-muted-foreground">
            The failed calls of each {if @kind == "mcp", do: "MCP server", else: "tool"}, of all its calls. A bar opens the error kinds of the failures.
          </p>
        </.card>
        <.card
          id="highest-cost"
          title={if @kind == "subagent", do: "Most spend", else: "Highest cost"}
        >
          <.bars id="cost-bars" bars={@cost_bars} empty={cost_empty(@kind)} />
          <p class="mt-3 text-xs text-muted-foreground">A bar opens the sessions.</p>
          <.how :if={@kind != "subagent"} id="highest-cost-how">
            <p>
              {if @kind == "skill",
                do: Metrics.label(:skill_cost),
                else: Metrics.label(:result_cost)}.
            </p>
          </.how>
        </.card>
        <.card :if={@kind == "skill"} id="skill-loads" title="Skill text in the context">
          <.loads loads={@loads} />
        </.card>
      </div>

      <Leverage.trim
        :if={@findings != []}
        here={@range.path}
        findings={@findings}
        title="What to change"
      />

      <.card id="toolset" title={table_title(@kind, @table.total)}>
        <div :if={@rows != []} class="mb-3">
          <Table.tools for="toolset-table" export="toolset" range={@range} total={@table.total} />
        </div>
        <.tool_table
          :if={@rows != [] and @kind in ["tool", "mcp"]}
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
        <.plugin_table
          :if={@rows != [] and @kind == "plugin"}
          id="toolset-table"
          rows={@rows}
          range={@range}
          table={@table}
          columns={@columns}
        />
        <.subagent_table
          :if={@rows != [] and @kind == "subagent"}
          id="toolset-table"
          rows={@rows}
          range={@range}
          access={@access}
          table={@table}
          columns={@columns}
        />
        <Table.pager :if={@rows != []} id="toolset-pager" table={@table} range={@range} />
        <.empty :if={@rows == []} range={@range}>{empty_text(@kind)}</.empty>
        <.tool_notes
          :if={@kind in ["tool", "mcp"]}
          kind={@kind}
          unnamed={@unnamed}
          unnamed_connect_failures={@unnamed_connect_failures}
          reporting={@reporting}
          context_sessions={@context_sessions}
          gap={@gap}
          bucket={@bucket}
        />
        <.skill_notes :if={@kind == "skill"} a={@a} coverage={@coverage} />
        <.plugin_notes :if={@kind == "plugin"} reporting={@reporting} />
        <.how :if={@kind == "subagent"} id="subagents-how">
          <p>
            A row is one type of subagent, from the requests of the subagents. A custom agent has its own row when Claude Code sends its name. Requests that say only "custom" share the row "custom". Share of session spend: the spend of the subagent, divided by the whole spend of the sessions that used it. A run is one start of a subagent, from the SubagentStart hook. Cost per run uses only the sessions that sent this hook. Cache read share: the cache reads of all input tokens.
          </p>
        </.how>
      </.card>
    </Layouts.app>
    """
  end

  defp table_title("skill", n), do: "#{Table.count(n)} #{if n == 1, do: "skill", else: "skills"}"

  defp table_title("plugin", n),
    do: "#{Table.count(n)} #{if n == 1, do: "plugin", else: "plugins"}"

  defp table_title("subagent", n),
    do: "#{Table.count(n)} #{if n == 1, do: "subagent type", else: "subagent types"}"

  defp table_title("mcp", n),
    do: "#{Table.count(n)} MCP #{if n == 1, do: "server", else: "servers"}"

  defp table_title(_kind, n), do: "#{Table.count(n)} #{if n == 1, do: "tool", else: "tools"}"

  defp empty_text("skill"), do: "No installed skill and no skill run in this period."
  defp empty_text("mcp"), do: "No MCP call with a server name in this period."
  defp empty_text("plugin"), do: "No installed plugin and no plugin use in this period."
  defp empty_text("subagent"), do: "No subagent request in this period."
  defp empty_text(_kind), do: "No tool call in this period."

  defp cost_empty("skill"), do: "No skill with a known cost in this period."
  defp cost_empty("subagent"), do: "No subagent request with a cost in this period."
  defp cost_empty(_kind), do: "No tool with a known result size in this period."

  # The sessions drill of a subagent type. A row without a type opens all sessions.
  defp subagent_dims(%{agent_type: nil}), do: []
  defp subagent_dims(%{agent_type: type}), do: [subagent: type]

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
                <span title="A skill of Claude Code itself, or a person whose client sends no list">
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
      The people who have the skill installed, and the people who ran it in the period. The link opens the sessions that ran the skill.
    </p>
    """
  end

  attr :loads, :list, required: true

  # The Skill tool loads of each skill and the size of the skill text that
  # each load adds to the context (`Geared.Analytics.Context.skills/1`).
  defp loads(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id="skill-loads-table" phx-hook="MobileTable" class="w-full text-sm">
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
            <td class="py-2.5 pr-4 text-sm">
              <Table.mobile_toggle
                id={"skill-loads-#{dom(s.skill || "unnamed")}-details"}
                label={s.skill || "skill with no name in the data"}
              />
              {s.skill || "skill with no name in the data"}
            </td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">{s.loads}</td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">{s.sessions}</td>
            <td class={[
              "py-2.5 text-right tabular-nums",
              !s.tokens_per_load && "text-muted-foreground"
            ]}>
              {if s.tokens_per_load, do: compact(s.tokens_per_load), else: "Not collected"}
            </td>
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
        A load is a call of the Skill tool. The skill name needs OTEL_LOG_TOOL_DETAILS=1. The size is the length of the skill text that the Geared client sends. "Not collected": the client of the session sent no length. The table above counts runs, which also include slash commands, so its numbers can be higher.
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
      <table id={@id} phx-hook="MobileTable" class="w-full min-w-[860px] text-sm">
        <thead>
          <tr>
            <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
            <.th>
              <span data-column-label={"Calls per #{bucket(@bucket)}"}>Trend</span><GearedWeb.Charts.axes
                x={String.capitalize(bucket(@bucket))}
                y="Calls"
              />
            </.th>
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @rows}
            id={"#{@id}-#{dom(row)}"}
            class="border-t border-border transition-colors hover:bg-muted"
          >
            <%= if @kind == "mcp" do %>
              <td class="py-2.5 pr-4 font-medium">
                <Table.mobile_toggle id={"#{@id}-#{dom(row)}-details"} label={row.server} />
                {row.server}
              </td>
              <td class="py-2.5 pr-4 text-right tabular-nums">{row.tools}</td>
              <td class="py-2.5 pr-4 text-right tabular-nums">
                <span
                  :if={row.installed == 0}
                  id={"#{@id}-#{dom(row)}-unlisted"}
                  class="text-muted-foreground"
                  title="No list of these people names it: a server of a plugin, or a client that sends no list."
                >
                  Not in a list
                </span>
                <span :if={row.installed > 0}>{Table.count(row.installed)}</span>
              </td>
              <td class="py-2.5 pr-4 text-right tabular-nums">
                {Table.count(row.people)}
                <span
                  :if={Mcp.unused?(row)}
                  id={"#{@id}-#{dom(row)}-unused"}
                  class="ml-1 rounded bg-warning/15 px-1.5 py-0.5 text-warning"
                >
                  Not used
                </span>
              </td>
              <td class="py-2.5 pr-4 text-right tabular-nums">
                <span
                  :if={row.connect_failures > 0}
                  id={"#{@id}-#{dom(row)}-connect-failures"}
                  class="rounded bg-destructive/15 px-1.5 py-0.5 text-destructive"
                >
                  {Table.count(row.connect_failures)}
                </span>
                <span
                  :if={row.connect_failures > 0}
                  id={"#{@id}-#{dom(row)}-connect-people"}
                  class="mt-0.5 block text-muted-foreground"
                >
                  {count(row.connect_people, "person", "people")}
                </span>
                <span :if={row.connect_failures == 0}>0</span>
              </td>
            <% else %>
              <td class="py-2.5 pr-4 font-medium">
                <Table.mobile_toggle id={"#{@id}-#{dom(row)}-details"} label={row.tool} />
                {row.tool}
              </td>
              <td class="py-2.5 pr-4 text-muted-foreground">{row.server || "–"}</td>
            <% end %>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                id={"#{@id}-#{dom(row)}-calls"}
                navigate={Filters.path(@range, @access, "/sessions", dim(row))}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.calls)}
              </.link>
            </td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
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
            <td :if={@kind != "mcp"} class="py-2.5 pr-4 text-right tabular-nums">
              {Table.count(row.people)}
            </td>
            <td class={["py-2.5 pr-4 text-right tabular-nums", !row.cost && "text-muted-foreground"]}>
              <%= cond do %>
                <% row.cost -> %>
                  {Metrics.format(:result_cost, row.cost)}
                <% row.tokens -> %>
                  <span title="No model of these sessions has a list price.">No price</span>
                <% row.calls == 0 -> %>
                  –
                <% true -> %>
                  Not collected
              <% end %>
            </td>
            <td
              :if={@kind == "mcp"}
              class={[
                "py-2.5 pr-4 text-right tabular-nums",
                !row.context_cost && "text-muted-foreground"
              ]}
            >
              {if row.context_cost, do: GearedWeb.Format.usd(row.context_cost), else: "–"}
            </td>
            <td class="py-2.5 pr-4 text-right text-muted-foreground">
              {if row.last_used, do: ago(row.last_used), else: "never"}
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
  attr :n, :integer, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :dims, :list, required: true

  # A count of people opens the list of those people on the adoption page,
  # for a viewer who may see every person.
  defp people_count(assigns) do
    ~H"""
    <.link
      :if={@n > 0 and @access.visible == :all}
      id={@id}
      navigate={Filters.path(@range, @access, "/adoption", @dims) <> "#person-numbers"}
      class="underline decoration-border underline-offset-2 hover:text-accent-ink"
    >
      {Table.count(@n)}
    </.link>
    <span :if={@n == 0 or @access.visible != :all}>{Table.count(@n)}</span>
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
      <table id={@id} phx-hook="MobileTable" class="w-full min-w-[860px] text-sm">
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
            <td class="py-2.5 pr-4 font-medium">
              <Table.mobile_toggle id={"#{@id}-#{dom(row.name)}-details"} label={row.name} />
              {row.name}
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.people_count
                id={"#{@id}-#{dom(row.name)}-installed"}
                n={row.installed}
                range={@range}
                access={@access}
                dims={[installed: row.name]}
              />
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              <.people_count
                id={"#{@id}-#{dom(row.name)}-ran"}
                n={row.used}
                range={@range}
                access={@access}
                dims={[ran: row.name]}
              />
              <span
                :if={row.installed > 0 and row.used == 0}
                id={"#{@id}-#{dom(row.name)}-unused"}
                class="ml-1 rounded bg-warning/15 px-1.5 py-0.5 text-warning"
              >
                Not used
              </span>
            </td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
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
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.runs)}</td>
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

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :table, Table, required: true
  attr :columns, :list, required: true

  defp plugin_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} phx-hook="MobileTable" class="w-full text-sm">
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
            <td class="py-2.5 pr-4 font-medium">
              <Table.mobile_toggle id={"#{@id}-#{dom(row.name)}-details"} label={row.name} />
              {row.name}
            </td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
              {Table.count(row.installed)}
            </td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
              {Table.count(row.used)}
              <span
                :if={Plugins.unused?(row)}
                id={"#{@id}-#{dom(row.name)}-unused"}
                class="ml-1 rounded bg-warning/15 px-1.5 py-0.5 text-warning"
              >
                Not used
              </span>
              <span
                :if={not row.seen}
                id={"#{@id}-#{dom(row.name)}-unseen"}
                class="ml-1 text-muted-foreground"
                title="No skill and no MCP server of this plugin is in a list, so Geared cannot see a use."
              >
                Not seen
              </span>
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

  attr :reporting, :integer, required: true

  defp plugin_notes(assigns) do
    ~H"""
    <p id="plugins-reporting" class="mt-3 text-xs text-muted-foreground">
      {count(@reporting, "person", "people")} sent a list of plugins in this period. Only Claude Code sends this list: the Geared client sends the plugins that enabledPlugins turns on at each session start. Codex, Gemini CLI, Cursor and OpenCode send no plugin list. Only people with a list count as installed.
    </p>
    <.how id="plugins-how">
      <p>
        The data does not name the plugin of a skill run or a tool call, so Geared links them by name. A person used a plugin when a skill of the plugin ran (Claude Code names it plugin:skill) or a tool of an MCP server of the plugin had a call (Claude Code names it mcp__plugin_&lt;plugin&gt;_&lt;server&gt;__&lt;tool&gt;). The plugin name is the part of the plugin key before "@". A plugin whose own name differs from its key does not match. The skill names need OTEL_LOG_TOOL_DETAILS=1, so without it a plugin can show "Not used" while people run its skills.
      </p>
      <p>
        "Not seen": no skill and no MCP server of the plugin is in a list, and nobody used one. A plugin with only commands, agents or hooks is always "Not seen", because the data does not link these to the plugin. "Not used" shows only for a plugin that Geared can see. Last used: the last hour with a use, from the 13 weeks before the end of the range.
      </p>
    </.how>
    """
  end

  attr :id, :string, required: true
  attr :rows, :list, required: true
  attr :range, :map, required: true
  attr :access, :map, required: true
  attr :table, Table, required: true
  attr :columns, :list, required: true

  defp subagent_table(assigns) do
    ~H"""
    <div class="overflow-x-auto">
      <table id={@id} phx-hook="MobileTable" class="w-full min-w-[860px] text-sm">
        <thead>
          <tr>
            <Table.header :for={c <- @columns} column={c} table={@table} range={@range} />
          </tr>
        </thead>
        <tbody class="text-xs">
          <tr
            :for={row <- @rows}
            id={"#{@id}-#{dom(row.agent_type || "none")}"}
            class="border-t border-border transition-colors hover:bg-muted"
          >
            <td class="py-2.5 pr-4 font-medium">
              <Table.mobile_toggle
                id={"#{@id}-#{dom(row.agent_type || "none")}-details"}
                label={subagent_name(row)}
              />
              {subagent_name(row)}
            </td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">
              <.link
                :if={row.sessions > 0 and row.agent_type}
                navigate={Filters.path(@range, @access, "/sessions", subagent_dims(row))}
                class="underline decoration-border underline-offset-2 hover:text-accent-ink"
              >
                {Table.count(row.sessions)}
              </.link>
              <span :if={row.sessions == 0 or !row.agent_type}>{Table.count(row.sessions)}</span>
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.people)}</td>
            <td data-summary class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.runs)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{Table.count(row.requests)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {usd_cell(row.cost)}
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{percent_cell(row.share)}</td>
            <td class="py-2.5 pr-4 text-right tabular-nums">
              {usd_cell(row.per_run)}
            </td>
            <td class="py-2.5 pr-4 text-right tabular-nums">{compact(row.tokens)}</td>
            <td class="py-2.5 text-right tabular-nums">{percent_cell(row.cache_read)}</td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  defp usd_cell(nil), do: "–"
  defp usd_cell(value), do: usd(value)

  defp percent_cell(nil), do: "–"
  defp percent_cell(share), do: "#{Float.round(share * 100, 1)}%"

  attr :kind, :string, required: true
  attr :unnamed, :map, required: true
  attr :unnamed_connect_failures, :integer, required: true
  attr :gap, :any, required: true
  attr :bucket, :integer, required: true
  attr :reporting, :integer, required: true
  attr :context_sessions, :integer, required: true

  defp tool_notes(assigns) do
    ~H"""
    <GearedWeb.HealthLive.gap id="mcp-gap" signal={:tool_details} gap={@gap} />
    <p :if={@kind == "mcp"} id="mcp-reporting" class="mt-3 text-xs text-muted-foreground">
      {count(@reporting, "person", "people")} sent a list of installed MCP servers in this period. The Geared client for Claude Code sends this list at each session start. The servers in the context sizes that the client sends at each turn end of Claude Code and Codex are a list too. Only people with a list count as installed.
    </p>
    <p
      :if={@kind == "mcp" and @context_sessions == 0}
      id="mcp-context-gap"
      class="mt-3 text-xs text-muted-foreground"
    >
      No session in this period sent context sizes, so the context cost of the MCP servers is not known. The Geared client sends them at each turn end of Claude Code and Codex.
    </p>
    <p :if={@unnamed.calls > 0} id="mcp-unnamed" class="mt-3 text-xs text-muted-foreground">
      {count(@unnamed.calls, "MCP call")} in {count(@unnamed.sessions, "session")} {if @unnamed.calls ==
                                                                                         1,
                                                                                       do: "has",
                                                                                       else: "have"} no server name, because Claude Code sends the names only with OTEL_LOG_TOOL_DETAILS=1.
      <.link id="mcp-health" navigate={~p"/data-health"} class="underline hover:text-foreground">
        Data health shows who does not send the tool details.
      </.link>
    </p>
    <p
      :if={@kind == "mcp" and @unnamed_connect_failures > 0}
      id="mcp-unnamed-connect"
      class="mt-3 text-xs text-muted-foreground"
    >
      {count(@unnamed_connect_failures, "failed connection")} {if @unnamed_connect_failures == 1,
        do: "has",
        else: "have"} no server name, because Claude Code sends the server name only with OTEL_LOG_TOOL_DETAILS=1.
    </p>
    <.how id="toolset-how">
      <p>
        {Metrics.label(:tool_failure_rate)}. A rate from fewer than {Metrics.low_confidence_events()} calls has the low confidence label. {Metrics.label(
          :result_cost
        )}. "Not collected": no call sent a result size. The trend shows the calls of each {bucket(
          @bucket
        )} of the range, oldest first.
      </p>
      <p :if={@kind == "mcp"}>
        Context cost: the size of the tools of the server in the context, in every request of each session that sent context sizes, at the cache read price. A tool that the agent lists by name only counts its name. A tool that the agent loads counts its full definition in every request, also before it loads, so this part is an upper bound. A person used a server when the server has a call in a session of the person. The calls of a tool in a session are the larger of the OpenTelemetry calls and the hook calls, so a Codex call from an exec call counts too. The failures come from OpenTelemetry only. "Not in a list": nobody who used the server has it in a list, for example a server of a plugin. Failed to connect: the times that Claude Code could not start or reach the server in the period, and the people of these sessions, from the mcp_server_connection event of OpenTelemetry. Only Claude Code sends this event. A server that never connects has no calls, so it can show here with 0 calls.
      </p>
      <p>
        Last used: the last hour with a call, from the {Mcp.last_weeks()} weeks before the end of the range.
      </p>
    </.how>
    """
  end

  attr :a, :map, required: true
  attr :coverage, Phoenix.LiveView.AsyncResult, required: true

  defp skill_notes(assigns) do
    ~H"""
    <.async_result :let={agents} assign={@coverage}>
      <p id="skills-coverage" class="mt-3 text-xs text-muted-foreground">
        {coverage_text(agents)}
        <.link
          :if={Enum.any?(agents, fn {_, p, a} -> p < a end)}
          id="skills-health"
          navigate={~p"/data-health"}
          class="underline hover:text-foreground"
        >Data health shows who does not send the skill list.</.link>
      </p>
    </.async_result>
    <p :if={@a.unnamed > 0} id="skills-unnamed" class="mt-2 text-xs text-muted-foreground">
      {@a.unnamed} sessions ran a skill without a name. Set OTEL_LOG_TOOL_DETAILS=1 to get the names.
    </p>
    <.how id="skills-how">
      <p>
        A run is a run of the skill, by the Skill tool or by a slash command. {Metrics.label(
          :skill_cost
        )}. The size of the skill text comes from the Geared client, with {Analytics.Context.bytes_per_token()} bytes for each token. Cost per run is the skill cost divided by the runs. The last run is from the {Skills.weeks()} weeks before the end of the range.
      </p>
    </.how>
    """
  end

  @doc """
  The people who sent a list of installed skills with each agent, from
  `Geared.Analytics.Health.coverage/2`, the same numbers as the data
  health page. Claude Code comes first, because the installed skills come
  from its lists only.
  """
  def coverage_text([]),
    do:
      "No person had a session start with an agent that sends a skill list in the last 30 days of the period."

  def coverage_text(agents) do
    agents = Enum.sort_by(agents, fn {agent, _, _} -> agent != "claude_code" end)

    "People who sent a skill list in the last 30 days of the period: " <>
      GearedWeb.HealthLive.agents_line(agents) <>
      ". Only the Claude Code lists count as installed."
  end

  defp count(n, noun), do: count(n, noun, "#{noun}s")

  defp count(1, noun, _plural), do: "1 #{noun}"
  defp count(n, _noun, plural), do: "#{Table.count(n)} #{plural}"
end
