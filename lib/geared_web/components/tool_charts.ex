defmodule GearedWeb.ToolCharts do
  use GearedWeb, :html

  alias Geared.{Analytics, Rollups}
  alias Geared.Analytics.{Context, Health, Mcp, Skills}
  alias GearedWeb.Charts

  @limit 24

  def load("T1", filters, _) do
    %{skills: skills} = Skills.list(filters)
    coverage = Health.coverage(filters, :skills)
    missing = for {"claude_code", sent, eligible} <- coverage, do: eligible - sent

    rows =
      for s <- Enum.take(skills, @limit) do
        %{
          name: s.name,
          dim: {:skill, s.name},
          low: min(s.installed, s.used),
          high: max(s.installed, s.used),
          dot: s.used,
          ring: s.installed,
          detail: "#{grouped(s.installed)} installed · #{grouped(s.used)} ran"
        }
      end

    %{
      rows: rows,
      count: length(skills),
      max: max(1, Enum.max(Enum.map(rows, & &1.high), fn -> 0 end)),
      note:
        "Each dot counts distinct people. People can run a skill without sending a list. " <>
          case missing do
            [n] ->
              "In the last 30 days of the period, #{n} eligible Claude Code users sent no list."

            [] ->
              "No Claude Code users qualified for the inventory count."
          end
    }
  end

  def load(id, filters, _) when id in ["T2", "T2tree"] do
    costs = Skills.page(filters).aggregates.cost
    runs = Enum.sum_by(costs, & &1.loads)
    sized = Enum.sum_by(costs, & &1.sized)
    eligible = Enum.filter(costs, &(&1.sized > 0 and &1.total > 0))

    rows =
      for {s, i} <- eligible |> Enum.take(@limit) |> Enum.with_index() do
        %{
          name: s.skill,
          dim: {:skill, s.skill},
          value: s.total,
          runs: s.loads,
          tokens: s.tokens,
          color: if(id == "T2tree", do: 1, else: if(i == 0, do: 3, else: 2)),
          detail:
            "#{usd(s.total)} · #{grouped(s.loads)} runs · #{grouped(s.tokens)} median tokens per run · #{grouped(s.sized)} sized"
        }
      end

    %{
      rows: rows,
      count: length(eligible),
      note:
        "Sizes cover #{grouped(sized)} of #{grouped(runs)} named runs. Both views show positive estimates for skills with measured runs. Estimates include load, cache and listing costs. Do not add them to request spend."
    }
  end

  def load("T4", filters, params) do
    servers = params["kind"] == "mcp"

    groups =
      Analytics.tool_results(filters)
      |> Enum.group_by(fn r ->
        case {servers, Mcp.parse(r.tool)} do
          {true, {server, _}} -> {:mcp_server, server}
          {false, nil} when is_binary(r.tool) -> {:tool, r.tool}
          _ -> nil
        end
      end)
      |> Map.delete(nil)

    rates =
      for {{_, name} = dim, tools} <- groups do
        n = Enum.sum_by(tools, & &1.calls)
        failures = Enum.sum_by(tools, & &1.failures)
        p = failures / n
        z = 1.96
        center = (p + z * z / (2 * n)) / (1 + z * z / n)
        half = z * :math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / (1 + z * z / n)
        low = max(0.0, center - half)
        high = min(1.0, center + half)

        %{
          name: name,
          dim: dim,
          dot: p,
          low: low,
          high: high,
          calls: n,
          failures: failures,
          detail: "#{grouped(failures)} / #{grouped(n)} · #{share_label(failures, n)}",
          interval: "#{share_label(low, 1)} to #{share_label(high, 1)}"
        }
      end

    group = if servers, do: "MCP servers", else: "built-in tools"
    rows = rates |> Enum.sort_by(&{-&1.dot, -&1.calls, &1.name}) |> Enum.take(@limit)

    %{
      rows: rows,
      count: length(rates),
      max: Enum.max([0.01 | Enum.map(rows, & &1.high)]),
      note:
        "Dots show failures divided by calls. Lines show 95% Wilson confidence intervals. The overall rate for #{group} is #{share_label(Enum.sum_by(rates, & &1.failures), Enum.sum_by(rates, & &1.calls))}. Select a row to see error categories."
    }
  end

  def load(id, filters, _) when id in ["T3", "T7"] do
    # Use the same size precedence as Context.context_by_tool/1. Keep unsized calls in the denominator.
    tools =
      Rollups.all("session_hour_tools", filters, """
      SELECT tool, sum(#{Mcp.calls_sql()}) AS calls,
        sum(size_calls + CASE WHEN hooked THEN 0 ELSE result_calls END) AS sized,
        sum(size_bytes + CASE WHEN hooked THEN 0 ELSE result_bytes END) AS bytes
      FROM rows WHERE tool IS DISTINCT FROM 'Skill' GROUP BY tool
      """)

    skills = if id == "T7", do: skill_sizes(filters), else: []

    sources =
      for r <- tools, r.sized > 0 do
        case Mcp.parse(r.tool) do
          {server, _} -> source(3, server, {:mcp_server, server}, r)
          :unnamed -> source(3, "Unnamed server", {:tool, r.tool}, r)
          nil -> source(2, r.tool || "Unnamed tool", {:tool, r.tool}, r)
        end
      end

    rows =
      (sources ++ Enum.filter(skills, &(&1.sized > 0)))
      |> Enum.group_by(& &1.color)
      |> Enum.sort()
      |> Enum.flat_map(fn {color, items} ->
        ranked =
          items
          |> Enum.group_by(& &1.dim)
          |> Enum.map(fn {_, group} -> combine(hd(group), group) end)
          |> Enum.sort_by(&{-&1.value, &1.name})

        {top, rest} = Enum.split(ranked, 10)

        other =
          if rest == [],
            do: [],
            else: [combine(%{color: color, name: "Other " <> kind(color), dim: nil}, rest)]

        top ++ other
      end)

    total = Enum.sum_by(rows, & &1.value)

    note =
      "Tool result sizes cover #{grouped(Enum.sum_by(tools, & &1.sized))} of #{grouped(Enum.sum_by(tools, & &1.calls))} calls. " <>
        if id == "T7" do
          "Skill text sizes cover #{grouped(Enum.sum_by(skills, & &1.sized))} of #{grouped(Enum.sum_by(skills, & &1.calls))} loads."
        else
          "This total excludes skill text."
        end

    rows =
      for r <- rows, id == "T3" or r.value > 0 do
        Map.merge(r, %{
          mean: r.value / r.sized,
          detail:
            "#{grouped(r.sized)} measured · #{grouped(r.value)} tokens · #{grouped(r.value / r.sized)} per call · #{share_label(r.value, total)}"
        })
      end

    %{rows: rows, total: total, note: note}
  end

  # Context.skills/1 reports a mean without the number of measured loads.
  defp skill_sizes(filters) do
    rows =
      Rollups.all("session_hour_tools", filters, """
      SELECT session_id, skill, sum(calls) AS calls, sum(result_calls) AS results, sum(result_bytes) AS bytes
      FROM rows WHERE tool = 'Skill' AND calls > 0 GROUP BY session_id, skill
      """)

    texts = Skills.session_text_bytes(Enum.map(rows, & &1.session_id))

    for r <- rows do
      result = if r.results > 0, do: div(r.bytes, r.results)
      bytes = texts[{r.session_id, r.skill}] || Skills.result_text_bytes(result)
      name = Geared.Ingest.Normalize.skill_name(r.skill)

      source(1, name || "Unnamed skill", {:skill, name}, %{
        calls: r.calls,
        sized: if(bytes, do: r.calls, else: 0),
        bytes: (bytes || 0) * r.calls
      })
    end
  end

  defp source(color, name, dim, r) do
    %{
      color: color,
      name: name,
      dim: dim,
      calls: r.calls,
      sized: r.sized,
      value: r.bytes / Context.bytes_per_token()
    }
  end

  defp combine(row, group) do
    Map.merge(row, %{sized: Enum.sum_by(group, & &1.sized), value: Enum.sum_by(group, & &1.value)})
  end

  defp kind(1), do: "skills"
  defp kind(2), do: "built-in tools"
  defp kind(3), do: "MCP servers"

  defp drill_path(_, nil, _), do: nil
  defp drill_path(_, {_, nil}, _), do: nil

  defp drill_path(id, {key, value}, query) do
    params = Map.put(query, key, value)
    if id == "T4", do: ~p"/tool-failures?#{params}", else: ~p"/sessions?#{params}"
  end

  def chart(assigns) do
    rows =
      Enum.map(
        assigns.data.rows,
        &Map.put(&1, :href, drill_path(assigns.id, &1.dim, assigns.query))
      )

    assigns = assign(assigns, :rows, rows)

    ~H"""
    <section
      id="tool-chart"
      class="space-y-4 rounded-xl border border-border bg-card p-4 text-sm tabular-nums sm:p-6"
    >
      <nav :if={@id == "T4"} class="flex gap-4" aria-label="Failure source">
        <.link
          :for={{kind, label} <- [{"tools", "Tools"}, {"mcp", "MCP servers"}]}
          patch={GearedWeb.ChartLinks.path("T4", Map.put(@query, :kind, kind))}
          aria-current={(@params["kind"] || "tools") == kind && "page"}
          class="aria-[current=page]:font-bold aria-[current=page]:underline"
        >{label}</.link>
      </nav>
      <p class="text-xs leading-5 text-muted-foreground">
        <span :if={Map.get(@data, :count, 0) > length(@rows)}>Showing {length(@rows)} of {@data.count}.</span>
        {@data.note}
      </p>
      <%= cond do %>
        <% @rows == [] -> %>
          <p class="rounded-lg bg-muted p-6 text-center">
            No data for this chart in the selected period.
          </p>
        <% @id in ["T1","T4"] -> %>
          <.dots rows={@rows} max={@data.max} skills={@id == "T1"} />
        <% @id in ["T2","T2tree"] -> %>
          <.cost rows={@rows} tree={@id == "T2tree"} />
        <% true -> %>
          <.context rows={@rows} total={@data.total} radial={@id == "T7"} />
      <% end %>
    </section>
    """
  end

  defp dots(assigns) do
    {peak, ticks} = Charts.scale(assigns.max, assigns.skills)
    assigns = assign(assigns, peak: peak, ticks: ticks)

    ~H"""
    <div class="space-y-1">
      <GearedWeb.Charts.axes
        x={if @skills, do: "People", else: "Failed calls (%)"}
        y={if @skills, do: "Skill", else: "Tool or server"}
      />
      <p :if={@skills} class="flex items-center gap-2 text-xs">
        <span class="size-3 rounded-full border-2 border-chart-1"></span>
        Installed <span class="ml-3 size-2 rounded-full bg-chart-2"></span>
        Ran
      </p>
      <div class="overflow-x-auto">
        <div class="min-w-[540px]">
          <div class="ml-[26%] mr-[34%] flex justify-between py-2 text-xs text-muted-foreground">
            <span :for={tick <- @ticks}>{if @skills, do: grouped(tick), else: share_label(tick, 1)}</span>
          </div>
          <a
            :for={r <- @rows}
            href={r.href}
            data-tip={description(r)}
            aria-label={description(r)}
            class="grid grid-cols-[26%_40%_34%] items-center rounded-md border-b border-border py-2.5 text-xs transition-colors hover:bg-muted focus:bg-muted"
          >
            <span class="truncate pr-4 font-medium">{r.name}</span>
            <span class="relative flex h-5 items-center">
              <span
                :for={tick <- @ticks}
                class="absolute h-8 border-l border-border"
                style={"left:#{100*tick/@peak}%"}
              ></span>
              <span
                class="absolute h-0.5 bg-chart-1/60"
                style={"left:#{100*r.low/@peak}%;width:#{100*(r.high-r.low)/@peak}%"}
              ></span>
              <span
                :if={@skills}
                class="absolute size-3.5 -translate-x-1/2 rounded-full border-2 border-chart-1 bg-background"
                style={"left:#{100*r.ring/@peak}%"}
              ></span>
              <span
                class="absolute size-2 -translate-x-1/2 rounded-full bg-chart-2"
                style={"left:#{100*r.dot/@peak}%"}
              ></span>
            </span>
            <span class="pl-4 text-right">{r.detail}<span
              :if={!@skills}
              class="block text-[11px] text-muted-foreground"
            >{r.interval}</span></span>
          </a>
        </div>
      </div>
    </div>
    """
  end

  defp description(r), do: Enum.join([r.name, r.detail] ++ List.wrap(r[:interval]), " · ")

  defp cost(assigns) do
    rows = assigns.rows
    runs = Enum.max_by(rows, & &1.runs).runs
    tokens = max(1, Enum.max_by(rows, & &1.tokens).tokens)

    assigns =
      assign(assigns,
        runs: runs,
        tokens: tokens,
        peak: hd(rows).value,
        tiles: if(assigns.tree, do: tiles(rows, 0, 0, 800, 360), else: [])
      )

    ~H"""
    <div>
      <p class="mb-3 text-xs text-muted-foreground">
        {if @tree,
          do: "Tile area shows estimated cost in USD.",
          else:
            "Bubble area shows estimated cost. Both axes use logarithmic scales with one added to each value."}
      </p>
      <GearedWeb.Charts.axes :if={!@tree} x="Runs (log scale)" y="Median tokens per run (log scale)" />
      <div class="overflow-x-auto">
        <svg
          viewBox="0 0 800 360"
          class="w-full min-w-[540px] fill-current text-xs"
          aria-label="Estimated skill costs"
        >
          <%= if @tree do %>
            <a
              :for={{r, x, y, w, h} <- @tiles}
              href={r.href}
              aria-label={description(r)}
              class="hover:opacity-80 focus:opacity-80"
            >
              <title>{description(r)}</title>
              <rect
                x={x}
                y={y}
                width={w}
                height={h}
                fill="var(--chart-1)"
                fill-opacity={0.22 + 0.6 * :math.sqrt(r.value / @peak)}
                stroke="var(--background)"
                stroke-width="2"
              />
              <g :if={w > 68 and h > 46} class="pointer-events-none">
                <rect
                  x={x + 5}
                  y={y + 5}
                  width={w - 10}
                  height="36"
                  rx="4"
                  fill="var(--background)"
                  opacity=".9"
                />
                <text x={x + 10} y={y + 20}>{short(r.name, trunc((w - 20) / 8))}</text>
                <text x={x + 10} y={y + 35} font-weight="600">{usd(r.value)}</text>
              </g>
            </a>
          <% else %>
            <text x="70" y="15">Median tokens per run</text>
            <text x="755" y="354" text-anchor="end">Runs</text>
            <g :for={i <- 0..4}>
              <path d={"M70 #{305-i*66} H755 M#{70+i*171.25} 41 V305"} stroke="var(--border)" />
              <text x="60" y={309 - i * 66} text-anchor="end">{tick(@tokens, i)}</text>
              <text x={70 + i * 171.25} y="332" text-anchor="middle">{tick(@runs, i)}</text>
            </g>
            <a
              :for={{r, i} <- Enum.with_index(@rows, 1)}
              href={r.href}
              aria-label={description(r)}
              transform={"translate(#{70+685*log_scale(r.runs,@runs)} #{305-264*log_scale(r.tokens,@tokens)})"}
              class="hover:stroke-foreground focus:stroke-foreground"
            >
              <title>{description(r)}</title>
              <circle
                r={32 * :math.sqrt(r.value / @peak)}
                fill={"var(--chart-#{r.color})"}
                fill-opacity=".78"
                stroke-width="1.5"
              />
              <text :if={r.value / @peak > 0.12} y="4" text-anchor="middle" fill="white" stroke="none">
                {i}
              </text>
            </a>
          <% end %>
        </svg>
      </div>
      <.key_list rows={@rows} />
    </div>
    """
  end

  defp log_scale(n, peak), do: :math.log(1 + n) / :math.log(1 + peak)

  defp tick(peak, i) do
    n = :math.pow(peak + 1, i / 4) - 1
    if n < 10, do: Float.round(n, 1), else: compact(n)
  end

  defp short(name, n),
    do: if(String.length(name) > n, do: String.slice(name, 0, n - 1) <> "…", else: name)

  defp tiles([row], x, y, w, h), do: [{row, x, y, w, h}]

  defp tiles(rows, x, y, w, h) do
    total = Enum.sum_by(rows, & &1.value)
    left = Enum.take_while(Enum.scan(rows, 0, &(&1.value + &2)), &(&1 < total / 2))
    {a, b} = Enum.split(rows, min(length(left) + 1, length(rows) - 1))
    ratio = Enum.sum_by(a, & &1.value) / total

    if w >= h do
      tiles(a, x, y, w * ratio, h) ++ tiles(b, x + w * ratio, y, w * (1 - ratio), h)
    else
      tiles(a, x, y, w, h * ratio) ++ tiles(b, x, y + h * ratio, w, h * (1 - ratio))
    end
  end

  defp context(assigns) do
    rows = assigns.rows

    groups =
      rows
      |> Enum.chunk_by(& &1.color)
      |> Enum.map(fn group ->
        color = hd(group).color
        %{name: kind(color), color: color, value: Enum.sum_by(group, & &1.value)}
      end)

    {peak, ticks} = Charts.scale(Enum.max_by(rows, & &1.mean).mean)

    assigns =
      assign(assigns,
        groups: groups,
        peak: peak,
        ticks: ticks,
        bars: segments(Enum.sort_by(rows, &(-&1.mean)), :sized)
      )

    ~H"""
    <div class="space-y-3">
      <p class="text-xs text-muted-foreground">
        {if @radial,
          do:
            "The angle of each segment shows its share of tokens. The inner ring groups sources. The outer ring shows each source.",
          else:
            "Width shows measured calls. Height shows average tokens per call. Area shows total tokens."} The total is {grouped(
          @total
        )} estimated tokens at {Context.bytes_per_token()} bytes per token.
      </p>
      <div class="flex flex-wrap gap-x-5 gap-y-1 text-xs">
        <span :for={g <- @groups} class="flex items-center gap-1.5">
          <span class="size-2.5 rounded-sm" style={"background:var(--chart-#{g.color})"}></span>
          {g.name} · {compact(g.value)} tokens · {share_label(g.value, @total)}
        </span>
      </div>
      <%= if @radial do %>
        <svg
          viewBox="-170 -170 340 340"
          class="mx-auto max-h-96 w-full fill-current"
          aria-label="Estimated input tokens by source"
        >
          <g transform="rotate(-90)" fill="none">
            <circle
              :for={{g, start, size} <- segments(@groups, :value)}
              r="92"
              pathLength="100"
              stroke-width="42"
              stroke={"var(--chart-#{g.color})"}
              stroke-dasharray={"#{size} 100"}
              stroke-dashoffset={-start}
            >
              <title>{g.name} · {compact(g.value)} tokens</title>
            </circle>
            <a
              :for={{{r, start, size}, i} <- Enum.with_index(segments(@rows, :value))}
              href={r.href}
              aria-label={description(r)}
              class="hover:opacity-70 focus:opacity-70"
            >
              <title>{description(r)}</title>
              <circle
                r="140"
                pathLength="100"
                stroke-width="50"
                stroke-opacity={0.5 + rem(i, 3) * 0.2}
                stroke={"var(--chart-#{r.color})"}
                stroke-dasharray={"#{size} 100"}
                stroke-dashoffset={-start}
              />
            </a>
          </g>
          <%= for {{r,start,size},i} <- Enum.with_index(segments(@rows,:value),1), size >= 4 do %>
            <% angle = (start + size / 2) * :math.pi() / 50 %>
            <text
              x={140 * :math.sin(angle)}
              y={-140 * :math.cos(angle) + 4}
              text-anchor="middle"
              font-size="12"
              font-weight="600"
              class="pointer-events-none"
            >
              {i}
            </text>
          <% end %>
          <text text-anchor="middle" font-size="22" font-weight="600">{compact(@total)}</text>
          <text text-anchor="middle" y="18" font-size="11">estimated tokens</text>
        </svg>
      <% else %>
        <GearedWeb.Charts.axes x="Measured calls" y="Mean tokens per call" />
        <div class="overflow-x-auto">
          <svg
            viewBox="0 0 800 330"
            class="min-w-[540px] w-full fill-current text-xs"
            aria-label="Measured calls and mean tokens per call"
          >
            <text x="62" y="16">Tokens per call</text>
            <g :for={tick <- @ticks}>
              <path d={"M62 #{285-245*tick/@peak} H790"} stroke="var(--border)" />
              <text x="55" y={289 - 245 * tick / @peak} text-anchor="end">{compact(tick)}</text>
            </g>
            <a
              :for={{r, start, size} <- @bars}
              href={r.href}
              aria-label={description(r)}
              class="hover:opacity-75 focus:opacity-75"
            >
              <title>{description(r)}</title>
              <rect
                x={62 + start * 7.28}
                y={285 - 245 * r.mean / @peak}
                width={size * 7.28}
                height={245 * r.mean / @peak}
                fill={"var(--chart-#{r.color})"}
                fill-opacity=".8"
                stroke="var(--background)"
              />
              <text
                :if={size > 7}
                x={62 + (start + size / 2) * 7.28}
                y={278 - 245 * r.mean / @peak}
                text-anchor="middle"
              >
                {short(r.name, trunc(size * 0.85))}
              </text>
            </a>
            <% calls = Enum.sum_by(@rows, & &1.sized) %>
            <% step = ceil(calls / 4) %>
            <text
              :for={n <- 0..calls//step}
              x={62 + 728 * n / calls}
              y="309"
              text-anchor={if n == calls, do: "end", else: "middle"}
            >
              {grouped(n)}
            </text>
          </svg>
        </div>
      <% end %>
      <.key_list rows={@rows} />
    </div>
    """
  end

  defp segments(rows, key) do
    total = Enum.sum_by(rows, &Map.fetch!(&1, key))

    {items, _} =
      Enum.map_reduce(rows, 0, fn row, start ->
        size = 100 * Map.fetch!(row, key) / total
        {{row, start, size}, start + size}
      end)

    items
  end

  defp key_list(assigns) do
    ~H"""
    <div class="mt-4 grid gap-x-5 sm:grid-cols-2 xl:grid-cols-3">
      <a
        :for={{r, i} <- Enum.with_index(@rows, 1)}
        href={r.href}
        data-tip={description(r)}
        class="flex min-w-0 items-start gap-2 rounded-md border-b border-border p-2 text-xs transition-colors hover:bg-muted focus:bg-muted"
      >
        <span class="mt-1 size-2 shrink-0 rounded-full" style={"background:var(--chart-#{r.color})"}></span>
        <span class="min-w-0">
          <span class="block break-all font-medium">{i}. {r.name}</span>
          <span class="text-muted-foreground">{r.detail}</span>
        </span>
      </a>
    </div>
    """
  end
end
