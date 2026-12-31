defmodule GearedWeb.FlowCharts do
  use GearedWeb, :html

  alias Geared.Analytics.{CostFlow, Sankey, SessionTimeFlow}
  alias GearedWeb.{ChartLinks, Viz}

  @size 8

  def load(id, filters, params) do
    cond do
      id in ["A2", "C6c"] and filters[:person] in [nil, ""] ->
        nil

      id in ["C6", "C6b"] and filters[:visible] != :all ->
        nil

      id == "A2" ->
        time_data(filters)

      id == "C6" and not Geared.Accounts.teams?() ->
        :no_teams

      id == "C6b" and not match?([_], filters.teams) and Geared.Accounts.teams?() ->
        :choose_team

      true ->
        dimension = Map.fetch!(%{"C6" => :team, "C6b" => :person, "C6c" => :session}, id)

        search =
          case params["find"] do
            q when is_binary(q) -> String.slice(String.trim(q), 0, 120)
            _ -> ""
          end

        page =
          case params["flow_page"] do
            p when is_binary(p) and byte_size(p) <= 8 ->
              case Integer.parse(p) do
                {n, ""} when n > 0 -> n
                _ -> 1
              end

            _ ->
              1
          end

        rows = CostFlow.paths(filters, dimension, search, (page - 1) * @size, @size)

        %{
          rows: rows,
          page: page,
          search: search,
          matches: Enum.reduce(rows, 0, &max(&1.matches, &2)),
          merged: Enum.sum_by(rows, &if(&1.merged, do: &1.amount, else: 0)),
          other: if(params["outcome"] == "other", do: CostFlow.other_sessions(filters))
        }
    end
  end

  defp time_data(filters) do
    rows = SessionTimeFlow.rows(filters)

    rows
    |> Enum.group_by(&{&1.state, &1.step, &1.merged})
    |> Enum.map(fn {{state, step, merged}, parts} ->
      sessions =
        parts
        |> Enum.group_by(& &1.session_id)
        |> Enum.map(fn {sid, events} ->
          %{
            session_id: sid,
            amount: Enum.sum_by(events, & &1.amount),
            event_at: Enum.max_by(events, & &1.event_at, NaiveDateTime).event_at
          }
        end)
        |> Enum.sort_by(&(-&1.amount))
        |> Enum.take(8)

      %{
        state: state,
        step: step,
        merged: merged,
        amount: Enum.sum_by(parts, & &1.amount),
        sessions: sessions
      }
    end)
  end

  def chart(%{data: nil} = assigns) do
    ~H"""
    <p class="text-sm text-muted-foreground">Select a person to see session details.</p>
    """
  end

  def chart(%{data: :no_teams} = assigns) do
    ~H"""
    <p class="text-sm">
      Teams are off.
      <.link href={ChartLinks.path("C6b", @query)} class="underline hover:text-accent-ink">
        See token cost by person.
      </.link>
    </p>
    """
  end

  def chart(%{data: :choose_team} = assigns) do
    ~H"""
    <.link href={ChartLinks.path("C6", @query)} class="text-sm underline hover:text-accent-ink">
      Select one team in the token cost chart.
    </.link>
    """
  end

  def chart(%{id: "A2"} = assigns) do
    paths = for r <- assigns.data, do: {["total", r.state, r.step, outcome(r.merged)], r.amount}

    chart =
      Sankey.build(paths, ["Session time", "State", "Next event", "Outcome"], fn
        0, _ ->
          %{label: "Session time"}

        2, key ->
          %{
            label: key,
            href:
              ChartLinks.path("A2", Map.put(assigns.query, :activity, key)) <> "#" <> anchor(key)
          }

        _, key ->
          %{label: key}
      end)

    groups = assigns.data |> Enum.group_by(& &1.step) |> Enum.sort_by(&elem(&1, 0))
    assigns = assign(assigns, chart: chart, groups: groups)

    ~H"""
    <div class="space-y-4 text-sm">
      <p :if={@chart.total == 0}>No session time for this selection.</p>
      <%= if @chart.total > 0 do %>
        <p>
          Band width shows elapsed time. Each session counts separately, even when sessions overlap. Home counts overlapping human minutes once.
        </p>
        <.diagram
          chart={@chart}
          format={&duration/1}
          label="Session time by activity and merge status"
        />
        <p class="text-xs text-muted-foreground">
          Each event gets the time since the previous event in the turn. This estimate includes time before manual decisions.
          We classify waits of up to 5 minutes by the next prompt or session end.
        </p>
        <p>
          Open a category to see the longest session totals per outcome and the latest event time in UTC.
        </p>
        <details
          :for={{key, parts} <- @groups}
          id={anchor(key)}
          open={@params["activity"] == key}
          class="group border-t border-border py-2 target:bg-muted/40"
        >
          <summary class="cursor-pointer font-medium hover:text-accent-ink">
            {key} <span class="ml-2">{duration(Enum.sum_by(parts, & &1.amount))}</span>
          </summary>
          <div :for={part <- parts} class="mt-3 space-y-1">
            <p class="text-xs text-muted-foreground">{outcome(part.merged)}</p>
            <.session_rows rows={part.sessions} query={@query} />
          </div>
        </details>
      <% end %>
    </div>
    """
  end

  def chart(assigns) do
    data = assigns.data

    sources =
      data.rows
      |> Enum.filter(& &1.shown)
      |> Enum.group_by(& &1.name)
      |> Enum.map(fn {name, rows} ->
        total = Enum.sum_by(rows, & &1.amount)
        merged = Enum.sum_by(rows, &if(&1.merged, do: &1.amount, else: 0))

        %{
          name: name,
          total: total,
          merged: merged,
          prompts: hd(rows).prompts,
          rows: rows,
          href: source_href(assigns, name)
        }
      end)
      |> Enum.sort_by(&{-&1.total, &1.name})
      |> Enum.with_index(1)

    keys = Map.new(sources, fn {s, i} -> {s.name, i} end)

    nodes =
      Map.new(sources, fn {s, i} ->
        label =
          if assigns.id == "C6c",
            do: "#{short(s.name, 9)} · #{prompt_count(s.prompts)}",
            else: short(s.name || "Unassigned", 26)

        {i, %{label: label, href: s.href, rank: i}}
      end)

    paths =
      for r <- data.rows do
        source = if r.shown, do: keys[r.name], else: :rest
        {["total", source, target(r)], r.amount}
      end

    name = Map.fetch!(%{"C6" => "Team", "C6b" => "Person", "C6c" => "Session"}, assigns.id)
    query = Map.merge(assigns.query, %{find: data.search, flow_page: data.page})
    other = ChartLinks.path(assigns.id, Map.put(query, :outcome, "other")) <> "#other-sessions"

    chart =
      Sankey.build(paths, ["Token cost", name, "Outcome"], fn
        0, _ ->
          %{label: "Period token cost"}

        1, :rest ->
          %{label: "Remaining token cost", href: "#flow-pages"}

        1, i ->
          nodes[i]

        2, :other ->
          %{label: "Other work", href: other, tone: :carry, rank: 2}

        2, :merged ->
          %{label: if(assigns.id == "C6c", do: "Other merged work", else: "Merged work"), rank: 1}

        2, url ->
          %{label: short(pr_label(url), 22), href: safe_url(url), rank: 0}
      end)

    assigns =
      assign(assigns,
        chart: chart,
        sources: sources,
        name: name,
        other: other,
        form: to_form(%{"find" => data.search}),
        page_query: query,
        size: @size
      )

    ~H"""
    <div class="space-y-4 text-sm">
      <p :if={@chart.total == 0}>No recorded token cost for this selection.</p>
      <%= if @chart.total > 0 do %>
        <p class="flex flex-wrap gap-x-5 gap-y-1 tabular-nums">
          <span><strong>{usd(@data.merged)}</strong>
          linked to merged work ({share_label(@data.merged, @chart.total)})</span>
          <.link href={@other} class="underline hover:text-accent-ink">{usd(
            @chart.total - @data.merged
          )} for other work</.link>
        </p>
        <.diagram
          chart={@chart}
          format={&usd/1}
          label={"Token cost by #{String.downcase(@name)} and merge status"}
        />
        <p class="text-xs leading-relaxed text-muted-foreground">
          Band width shows dollars. Each session splits its cost equally across its pull requests. A later merge can change the share.
          Other work includes reviews, open work and sessions without a pull request.
          <span :if={@id == "C6c"}>Counts include human prompts in this period. The chart names up to 12 merged pull requests per page. A link does not identify which prompt caused a merge.</span>
        </p>
        <div id="flow-pages" class="flex flex-wrap items-center justify-between gap-3">
          <.form
            for={@form}
            action={ChartLinks.path(@id, @query)}
            method="get"
            id="flow-search"
            class="flex items-start gap-2"
          >
            <input
              :for={{k, v} <- @query}
              :if={k != :person}
              type="hidden"
              name={to_string(k)}
              value={v}
            />
            <.input
              field={@form[:find]}
              id="flow-find"
              type="search"
              maxlength="120"
              aria-label={"Find by #{@name}"}
              placeholder={"Find by #{@name}"}
            />
            <button id="flow-submit" class="rounded-lg border border-border px-3 py-2 hover:bg-muted">Search</button>
          </.form>
          <div class="flex items-center gap-3 text-xs">
            <.link
              :if={@data.page > 1}
              href={ChartLinks.path(@id, %{@page_query | flow_page: @data.page - 1})}
              class="underline"
            >Previous</.link>
            <span>{@data.matches} matches</span>
            <.link :if={@data.search != ""} href={ChartLinks.path(@id, @query)} class="underline">Clear search</.link>
            <.link
              :if={@data.matches > @data.page * @size}
              href={ChartLinks.path(@id, %{@page_query | flow_page: @data.page + 1})}
              class="underline"
            >Show next {@size}</.link>
          </div>
        </div>
        <div
          :for={{s, _} <- @sources}
          class="flex flex-wrap justify-between gap-2 border-t border-border py-2 tabular-nums"
        >
          <div class="min-w-0 break-all">
            <.link :if={s.href} href={s.href} class="underline hover:text-accent-ink">{s.name}</.link>
            <span :if={!s.href}>{s.name || "Unassigned"}</span>
            <span :if={@id == "C6c"} class="ml-2">{prompt_count(s.prompts)}</span>
          </div>
          <span>{usd(s.total)} ({share_label(s.merged, s.total)} merged)</span>
          <div :if={@id == "C6c"} class="flex w-full flex-wrap gap-3 text-xs text-muted-foreground">
            <.link
              :for={r <- s.rows}
              :if={safe_url(r.url)}
              href={r.url}
              class="underline hover:text-accent-ink"
            >{pr_label(r.url)} ({usd(r.amount)})</.link>
          </div>
        </div>
        <section :if={@data.other} id="other-sessions" class="space-y-2 border-t border-border pt-4">
          <h3 class="font-semibold">Sessions with the highest token cost outside merged work</h3>
          <.session_rows rows={@data.other} query={@query} />
        </section>
      <% end %>
    </div>
    """
  end

  defp diagram(assigns) do
    count = assigns.chart.columns |> Enum.map(&length(&1.nodes)) |> Enum.max()
    assigns = assign(assigns, height: max(280, count * 34))

    ~H"""
    <div class="overflow-x-auto">
      <div class="min-w-[700px]">
        <Viz.sankey id="flow-diagram" chart={@chart} format={@format} label={@label} height={@height} />
      </div>
    </div>
    """
  end

  defp session_rows(assigns) do
    ~H"""
    <.link
      :for={r <- @rows}
      href={~p"/sessions/#{r.session_id}?#{@query}"}
      class="flex flex-wrap justify-between gap-2 rounded py-1 hover:bg-muted"
    >
      <span class="break-all underline">{r.session_id}</span>
      <span :if={r[:event_at]}>{Calendar.strftime(r.event_at, "%Y-%m-%d %H:%M:%S")}
      <span class="ml-2">{duration(r.amount)}</span></span>
      <span :if={!r[:event_at]}>{usd(r.amount)}</span>
    </.link>
    """
  end

  defp source_href(_, nil), do: nil

  defp source_href(%{id: "C6", query: q, teams: true}, name),
    do: ChartLinks.path("C6b", Map.put(q, :team, name))

  defp source_href(%{id: "C6b", query: q}, name),
    do: ChartLinks.path("C6c", Map.put(q, :person, name))

  defp source_href(%{id: "C6c", query: q}, name), do: ~p"/sessions/#{name}?#{q}"
  defp source_href(_, _), do: nil

  defp target(%{merged: false}), do: :other
  defp target(%{url: nil}), do: :merged
  defp target(row), do: row.url
  defp prompt_count(1), do: "1 prompt"
  defp prompt_count(n), do: "#{n} prompts"
  defp outcome(true), do: "Merged work"
  defp outcome(false), do: "No merged work"
  defp anchor(step), do: "flow-" <> String.replace(step, " ", "-")
  defp short(s, n), do: if(String.length(s) > n, do: String.slice(s, 0, n - 1) <> "…", else: s)

  defp pr_label(url),
    do: url |> String.replace_prefix("https://github.com/", "") |> String.replace("/pull/", " #")

  defp safe_url("https://github.com/" <> _ = url), do: url
  defp safe_url(_), do: nil
end
