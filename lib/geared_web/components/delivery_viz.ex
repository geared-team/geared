defmodule GearedWeb.DeliveryViz do
  @moduledoc """
  The charts of each merged change (`Geared.Analytics.Outcomes.merged/1`):

  - `lanes/1`: a lane for each person with a dot for each merged change,
    under the token cost and the merges of each bucket, each as a share of its
    own busiest bucket. Above 25 people, a lane for each team.
  - `cost_dots/1`: the cost of the sessions of each merged change, by
    agent, on a log scale, with the average of each agent and bucket.

  Up to 600 dots, each dot is a mark with a tooltip. Above that, the dots
  of a lane or an agent are a few SVG paths, so the page stays small, and
  the lanes and averages keep their tooltips.
  """

  use Phoenix.Component

  import GearedWeb.Format
  import GearedWeb.Charts, only: [switch: 1, th: 1, td: 1]

  alias GearedWeb.Charts
  alias Geared.Analytics.Stats

  @max_lanes 25
  @circles 600
  @thin 5
  @width 900
  @split 4

  # The size classes of a dot: the lines of the change below each limit,
  # and the radius. The area grows with the lines, so a split change shows
  # as smaller dots.
  @sizes [{50, 2.0, "under 50"}, {200, 3.0, "50 to 199"}, {1000, 4.5, "200 to 999"}]
  @largest {6.0, "1,000 or more"}
  # A change without a line count is a ring of this radius.
  @unknown 2.5

  @doc "The bucket of the lines: hour up to 2 days, day up to 14 days, else week."
  def bucket(since, until) do
    hours = NaiveDateTime.diff(until, since, :hour)

    cond do
      hours <= 48 -> "hour"
      hours <= 14 * 24 -> "day"
      true -> "week"
    end
  end

  @doc """
  The frame of the charts: the window of `filters` in local time, its
  bucket and the changes of Geared in it, at their hour. The window
  starts earlier when a merged change is older than its start.
  """
  def frame(filters, changes) do
    [since, until] = Geared.Analytics.local_times([filters.since, filters.until])
    since = Enum.min([since | Enum.map(changes, & &1.local)], NaiveDateTime)

    %{
      since: since,
      until: until,
      bucket: bucket(since, until),
      markers: Geared.Annotations.markers(filters, "hour")
    }
  end

  @doc "The start of the bucket of a local time, as `Geared.Analytics.series/2` gives it."
  def bucket_of(%NaiveDateTime{} = t, "hour"),
    do: %{t | minute: 0, second: 0, microsecond: {0, 0}}

  def bucket_of(t, "day"), do: NaiveDateTime.new!(NaiveDateTime.to_date(t), ~T[00:00:00])

  def bucket_of(t, "week"),
    do: NaiveDateTime.new!(Date.beginning_of_week(NaiveDateTime.to_date(t)), ~T[00:00:00])

  @doc "Each value as a share of the largest one. All zeros stay zeros."
  def index(values) do
    top = Enum.max([0 | values])
    Enum.map(values, &if(top > 0, do: &1 / top, else: 0.0))
  end

  @doc """
  The lanes of `lanes/1`. `people` are rows with `person` and `spend`
  (`Geared.Analytics.People.numbers/1`) and `changes` the merged changes,
  each with the team of its session. A person with token cost or a merged
  change gets a lane: changes without a person go to a "No person" lane.

  `team_of` maps a person to a team, or is nil without teams. The team of
  a lane is the team of most of its changes, and `team_of` gives it to a
  person without a change. Without teams, nothing has a team.

  Up to #{@max_lanes} people, a lane for each person, in groups by team.
  Above that, a lane for each team when there are teams, with the changes
  of that team, else the #{@max_lanes} people with the most merges and
  `more`, the number of other people.
  """
  def lanes(people, changes, team_of) do
    changes = if team_of, do: changes, else: Enum.map(changes, &%{&1 | team: nil})
    team_of = team_of || %{}
    by_person = Enum.group_by(changes, & &1.person)
    spend = Map.new(people, &{&1.person, &1.spend || 0.0})

    people_lanes =
      (Map.keys(spend) ++ Map.keys(by_person))
      |> Enum.uniq()
      |> Enum.map(fn p ->
        mine = by_person[p] || []
        team = if mine == [], do: team_of[p], else: main_team(mine)
        lane(p, if(p, do: p, else: "No person"), team, mine, spend[p] || 0.0)
      end)
      |> Enum.reject(&(&1.merged == 0 and &1.spend == 0))

    idle = Enum.count(people_lanes, &(&1.merged == 0 and &1.key != nil))
    by_team = Enum.group_by(people_lanes, & &1.team)
    changes_by_team = Enum.group_by(changes, & &1.team)
    teams = Enum.uniq(Map.keys(by_team) ++ Map.keys(changes_by_team))

    {kind, lanes, more} =
      cond do
        length(people_lanes) <= @max_lanes ->
          {:people, group(people_lanes), 0}

        length(teams) > 1 ->
          team_lanes =
            for team <- teams do
              ls = by_team[team] || []

              team
              |> lane(team_label(team), team, changes_by_team[team] || [], sum(ls, :spend))
              |> Map.put(:people, Enum.count(ls, &(&1.key != nil)))
            end

          {:teams, Enum.sort_by(team_lanes, &order/1), 0}

        true ->
          {shown, rest} = people_lanes |> Enum.sort_by(&order/1) |> Enum.split(@max_lanes)
          {:people, shown, Enum.count(rest, &(&1.key != nil))}
      end

    %{
      kind: kind,
      lanes: lanes,
      more: more,
      idle: idle,
      groups?: kind == :people and length(teams) > 1
    }
  end

  # The team of most of the changes, a named team on a tie with no team.
  defp main_team(changes) do
    changes
    |> Enum.frequencies_by(& &1.team)
    |> Enum.max_by(fn {team, n} -> {n, team != nil} end)
    |> elem(0)
  end

  defp lane(key, label, team, changes, spend) do
    merged = length(changes)

    %{
      key: key,
      label: label,
      team: team,
      changes: changes,
      merged: merged,
      spend: spend,
      per_change: if(merged > 0 and spend > 0, do: spend / merged)
    }
  end

  defp group(lanes) do
    lanes
    |> Enum.group_by(& &1.team)
    |> Enum.sort_by(fn {team, ls} -> {-sum(ls, :merged), is_nil(team), team} end)
    |> Enum.flat_map(fn {_team, ls} -> Enum.sort_by(ls, &order/1) end)
  end

  defp order(lane), do: {-lane.merged, -lane.spend, lane.label}
  defp sum(rows, field), do: rows |> Enum.map(&Map.fetch!(&1, field)) |> Enum.sum()

  @doc """
  The average cost of each agent and bucket: `%{agent => [%{bucket,
  average, count, thin?}]}`, in time order. Changes without a cost are not
  in it. A bucket with fewer than #{@thin} changes is thin.
  """
  def weekly(changes, bucket) do
    changes
    |> Enum.filter(& &1.cost)
    |> Enum.group_by(& &1.agent)
    |> Map.new(fn {agent, cs} ->
      points =
        cs
        |> Enum.group_by(&bucket_of(&1.local, bucket))
        |> Enum.sort_by(&elem(&1, 0), NaiveDateTime)
        |> Enum.map(fn {b, in_bucket} ->
          n = length(in_bucket)
          %{bucket: b, average: sum(in_bucket, :cost) / n, count: n, thin?: n < @thin}
        end)

      {agent, points}
    end)
  end

  @doc """
  The size class of a change with `lines` lines changed: 0 to 3, from the
  smallest dot to the largest, or `:unknown` without a line count.
  """
  def size_class(nil), do: :unknown

  def size_class(lines) do
    Enum.find_index(@sizes, fn {limit, _r, _label} -> lines < limit end) || length(@sizes)
  end

  @doc "The radius of the dots of a size class of `size_class/1`."
  def radius(:unknown), do: @unknown
  def radius(class) when class < length(@sizes), do: @sizes |> Enum.at(class) |> elem(1)
  def radius(_largest), do: elem(@largest, 0)

  @doc "The lines added plus deleted of a change, nil without a line count."
  def lines(%{additions: a, deletions: d}) when is_integer(a) and is_integer(d), do: a + d
  def lines(_change), do: nil

  # The size classes with their radius and label, for the legend.
  defp size_legend do
    for({_limit, r, label} <- @sizes, do: {r, label}) ++ [@largest]
  end

  @doc """
  The sentence about the sessions with #{@split} or more pull requests, nil
  without one. The cost of a session splits across all of its pull
  requests (`sessions` of `Geared.Analytics.Outcomes.merged/1`), so each
  of their changes costs less. A stack of small pull requests is good
  practice, so the sentence does not judge it.
  """
  def split_text(changes) do
    split = fn change -> for s <- Map.get(change, :sessions, []), s.prs >= @split, do: s.id end
    from_split = Enum.filter(changes, &(split.(&1) != []))

    if from_split != [] do
      sessions = from_split |> Enum.flat_map(split) |> Enum.uniq() |> length()

      "#{count(sessions, "session")} opened #{@split} or more pull requests each, and #{length(from_split)} of the #{count(length(changes), "merged change")} came from them. The cost of a session splits across all its pull requests, so each of these changes costs less."
    end
  end

  @doc """
  The headline and the takeaway of `lanes/1`. `buckets` is the list of
  buckets, `spend` and `merges` map a bucket to a number.
  """
  def lanes_text(laid, changes, buckets, spend, merges, bucket) do
    people = changes |> Enum.map(& &1.person) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()
    teams = if laid.kind == :teams, do: " in #{length(laid.lanes)} teams", else: ""
    top = laid.lanes |> Enum.filter(& &1.key) |> Enum.max_by(& &1.merged, fn -> nil end)

    peaks =
      case {peak(buckets, spend), peak(buckets, merges)} do
        {nil, nil} -> ""
        {same, same} -> " Token cost and merges both peaked #{at(same, bucket)}."
        {nil, m} -> " Merges peaked #{at(m, bucket)}."
        {s, nil} -> " Token cost peaked #{at(s, bucket)}."
        {s, m} -> " Token cost peaked #{at(s, bucket)}, merges #{at(m, bucket)}."
      end

    idle =
      case laid.idle do
        0 -> ""
        1 -> " 1 person had token costs but no merges."
        n -> " #{n} people had token costs but no merges."
      end

    by = if people > 0, do: " by #{count(people, "person", "people")}", else: ""

    lines =
      case Enum.reject(Enum.map(changes, &lines/1), &is_nil/1) do
        [] -> ""
        known -> " (#{count(Enum.sum(known), "line")})"
      end

    %{
      headline: "#{count(length(changes), "change")}#{lines} merged#{by}#{teams}.#{peaks}",
      takeaway:
        if(top && top.merged > 0,
          do: "#{short(top.label)} merged the most changes (#{top.merged}).#{idle}",
          else: String.trim(idle)
        )
    }
  end

  defp peak(buckets, values) do
    best = Enum.max_by(buckets, &Map.get(values, &1, 0), fn -> nil end)
    if best && Map.get(values, best, 0) > 0, do: best
  end

  defp at(b, "week"), do: "in the week of #{Calendar.strftime(b, "%b %-d")}"
  defp at(b, "day"), do: "on #{Calendar.strftime(b, "%b %-d")}"
  defp at(b, "hour"), do: "at #{b.hour}h on #{Calendar.strftime(b, "%b %-d")}"

  @doc "The headline of `cost_dots/1`: the average cost of a change of each agent."
  def cost_text(changes) do
    agents = agents(changes)

    case agents do
      [] ->
        nil

      [{_agent, cs}] ->
        "A merged change costs #{usd(average(cs))} on average."

      [{first, cs} | rest] ->
        others =
          Enum.map_join(rest, ", ", fn {a, cs} ->
            "a #{agent_label(a)} change #{usd(average(cs))}"
          end)

        "A #{agent_label(first)} change costs #{usd(average(cs))} on average, #{others}."
    end
  end

  # The agents with a priced change, the most changes first, with their
  # priced changes.
  defp agents(changes) do
    changes
    |> Enum.filter(& &1.cost)
    |> Enum.group_by(& &1.agent)
    |> Enum.sort_by(fn {agent, cs} -> {-length(cs), agent} end)
  end

  defp average(cs), do: sum(cs, :cost) / length(cs)

  defp count(n, one, many \\ nil)
  defp count(1, one, _many), do: "1 #{one}"
  defp count(n, one, many), do: "#{grouped(n)} #{many || one <> "s"}"

  defp short(nil), do: "No person"
  defp short(label), do: label |> String.split("@") |> hd()

  @doc """
  A lane for each person (or team) with a dot for each merged change, at
  its merge time, under two lines: spend and merged changes of each
  bucket, each as a share of its own busiest bucket. A band marks the
  bucket with the most merges, and the changes of Geared are dashed lines.
  """
  attr :id, :string, required: true
  attr :laid, :map, required: true, doc: "from `lanes/3`"
  attr :since, NaiveDateTime, required: true
  attr :until, NaiveDateTime, required: true
  attr :bucket, :string, required: true
  attr :buckets, :list, required: true
  attr :spend, :map, required: true, doc: "bucket => spend"
  attr :merges, :map, required: true, doc: "bucket => merged changes"
  attr :markers, :list, default: [], doc: "`{local time, title}`"
  attr :colors, :map, default: %{}, doc: "team => CSS color"
  attr :href, :any, default: nil, doc: "fn lane -> link or nil"

  def lanes(assigns) do
    gutter = 150
    right = 150
    top = 18
    panel_h = 84
    lanes_top = top + panel_h + 18
    lane_h = if assigns.laid.kind == :teams, do: 26, else: 20
    group_gap = if assigns.laid.groups?, do: 14, else: 0
    plot_w = @width - gutter - right
    x = scale_x(assigns.since, assigns.until, gutter, plot_w)
    circles? = assigns.laid.lanes |> Enum.map(& &1.merged) |> Enum.sum() <= @circles

    {laid_lanes, bottom} =
      assigns.laid.lanes
      |> Enum.chunk_by(& &1.team)
      |> Enum.reduce({[], lanes_top}, fn ls, {acc, y} ->
        y = if acc == [], do: y, else: y + group_gap

        {placed, y} =
          Enum.map_reduce(ls, y, fn lane, y ->
            {place_lane(lane, y, lane_h, x, circles?), y + lane_h}
          end)

        heading =
          if assigns.laid.groups?, do: [{:team, hd(ls).team, y - length(ls) * lane_h}], else: []

        {acc ++ heading ++ Enum.map(placed, &{:lane, &1}), y}
      end)

    spend_line = line_points(assigns.spend, &usd(&1 * 1.0), assigns, x, top, panel_h)

    merge_line =
      line_points(assigns.merges, &count(&1, "merged change"), assigns, x, top, panel_h)

    busiest = peak(assigns.buckets, assigns.merges)

    assigns =
      assign(assigns,
        width: @width,
        height: bottom + 26,
        gutter: gutter,
        plot_right: @width - right,
        top: top,
        panel_bottom: top + panel_h,
        lanes_top: lanes_top,
        bottom: bottom,
        rows: laid_lanes,
        circles?: circles?,
        size_legend: size_legend(),
        unknown_r: @unknown,
        spend_line: spend_line,
        merge_line: merge_line,
        line_labels: line_labels(spend_line, merge_line),
        band: busiest && span(busiest, assigns, x),
        ticks: ticks(assigns, x),
        marks: for({t, title} <- assigns.markers, do: {x.(t), title})
      )

    ~H"""
    <div id={@id}>
      <.switch
        id={@id}
        label={
          if @laid.kind == :teams, do: "Merged changes by team", else: "Merged changes by person"
        }
      >
        <:chart>
          <GearedWeb.Charts.axes
            x={"Merge time (#{@bucket} intervals)"}
            y={
              if @laid.kind == :teams,
                do: "Token cost (USD) and merges above, teams below",
                else: "Token cost (USD) and merges above, people below"
            }
          />
          <GearedWeb.Charts.plot width={@width} height={@height}>
            <g :if={@band}>
              <rect
                x={elem(@band, 0)}
                y={@top}
                width={max(elem(@band, 1) - elem(@band, 0), 1)}
                height={@bottom - @top}
                class="fill-foreground/5"
              />
              <text x={elem(@band, 0) + 4} y={@top - 6} font-size="9" class="fill-muted-foreground">
                Most merges
              </text>
            </g>
            <line
              :for={y <- [@top, @panel_bottom]}
              x1={@gutter}
              x2={@plot_right}
              y1={y}
              y2={y}
              class="stroke-border"
            />
            <text
              x={@gutter - 8}
              y={@top + 4}
              text-anchor="end"
              font-size="9"
              class="fill-muted-foreground"
            >
              Busiest
            </text>
            <text
              x={@gutter - 8}
              y={@panel_bottom + 3}
              text-anchor="end"
              font-size="9"
              class="fill-muted-foreground"
            >
              0
            </text>
            <polyline
              points={points(@merge_line)}
              fill="none"
              class="stroke-muted-foreground"
              stroke-width="2"
              stroke-linejoin="round"
            />
            <polyline
              points={points(@spend_line)}
              fill="none"
              class="stroke-foreground"
              stroke-width="2"
              stroke-linejoin="round"
            />
            <g :for={{line, name, class, label_y} <- @line_labels}>
              <circle
                :for={p <- line}
                cx={p.x}
                cy={p.y}
                r="6"
                class="fill-transparent"
                data-step
              >
                <title>{name} · {Charts.bucket_label(p.bucket, @bucket)}: {p.text}</title>
              </circle>
              <text
                :if={line != []}
                x={List.last(line).x + 8}
                y={label_y + 3}
                font-size="10"
                font-weight="600"
                class={class}
              >
                {name}
              </text>
            </g>
            <g :for={row <- @rows}>
              <%= case row do %>
                <% {:team, team, y} -> %>
                  <text
                    x={@gutter - 8}
                    y={y - 3}
                    text-anchor="end"
                    font-size="9"
                    font-weight="600"
                    class="fill-muted-foreground"
                  >
                    {team_label(team)}
                  </text>
                <% {:lane, lane} -> %>
                  <rect
                    x="0"
                    y={lane.cy - lane.h / 2}
                    width={@width}
                    height={lane.h}
                    class="fill-transparent hover:fill-foreground/5"
                    data-step={!@circles? && "true"}
                  >
                    <title>{lane_title(lane)}</title>
                  </rect>
                  <line
                    x1={@gutter}
                    x2={@plot_right}
                    y1={lane.cy}
                    y2={lane.cy}
                    class="stroke-border"
                    pointer-events="none"
                  />
                  <a
                    :if={@href && @href.(lane)}
                    href={@href.(lane)}
                    data-phx-link={if @laid.kind == :teams, do: "patch", else: "redirect"}
                    data-phx-link-state="push"
                  >
                    <text
                      x={@gutter - 8}
                      y={lane.cy + 3.5}
                      text-anchor="end"
                      font-size="10"
                      class="fill-foreground hover:underline"
                    >
                      {short(lane.label)}
                    </text>
                  </a>
                  <text
                    :if={!(@href && @href.(lane))}
                    x={@gutter - 8}
                    y={lane.cy + 3.5}
                    text-anchor="end"
                    font-size="10"
                    class="fill-muted-foreground"
                  >
                    {short(lane.label)}
                  </text>
                  <text
                    x={@plot_right + 10}
                    y={lane.cy + 3.5}
                    font-size="10"
                    class="fill-muted-foreground tabular-nums"
                    pointer-events="none"
                  >
                    {lane_note(lane)}
                  </text>
                  <circle
                    :for={dot <- lane.dots}
                    cx={dot.x}
                    cy={dot.y}
                    r={dot.r}
                    style={dot_style(dot.class, Map.get(@colors, lane.team, "var(--chart-2)"))}
                    class={if dot.class != :unknown, do: "stroke-card"}
                    stroke-width={if dot.class == :unknown, do: "1.2", else: "0.8"}
                    data-step
                  >
                    <title>{dot.title}</title>
                  </circle>
                  <%= for {r, unknown?, d} <- lane.paths do %>
                    <path
                      d={d}
                      fill="none"
                      style={"stroke: #{Map.get(@colors, lane.team, "var(--chart-2)")}"}
                      stroke-width={2 * r}
                      stroke-linecap="round"
                      stroke-opacity="0.75"
                      pointer-events="none"
                    />
                    <path
                      :if={unknown?}
                      d={d}
                      fill="none"
                      class="stroke-card"
                      stroke-width={2 * r - 2.4}
                      stroke-linecap="round"
                      pointer-events="none"
                    />
                  <% end %>
              <% end %>
            </g>
            <g :for={{mx, title} <- @marks}>
              <line
                x1={mx}
                x2={mx}
                y1={@top}
                y2={@bottom}
                class="stroke-muted-foreground"
                stroke-dasharray="3 3"
                pointer-events="none"
              />
              <circle cx={mx} cy={@top} r="3" class="fill-foreground" data-step>
                <title>Change: {title}</title>
              </circle>
            </g>
            <text
              :for={{tx, label} <- @ticks}
              x={tx}
              y={@bottom + 16}
              font-size="9"
              class="fill-muted-foreground"
            >
              {label}
            </text>
          </GearedWeb.Charts.plot>
          <div
            id={"#{@id}-sizes"}
            class="mt-1 flex flex-wrap items-center gap-x-4 gap-y-1 text-xs text-muted-foreground"
          >
            <span>Dot size, lines changed:</span>
            <span :for={{r, label} <- @size_legend} class="inline-flex items-center gap-1.5">
              <svg width="14" height="14" viewBox="0 0 14 14" aria-hidden="true">
                <circle cx="7" cy="7" r={r} class="fill-muted-foreground" />
              </svg>
              {label}
            </span>
            <span class="inline-flex items-center gap-1.5">
              <svg width="14" height="14" viewBox="0 0 14 14" aria-hidden="true">
                <circle
                  cx="7"
                  cy="7"
                  r={@unknown_r}
                  class="fill-card stroke-muted-foreground"
                  stroke-width="1.2"
                />
              </svg>
              no line count
            </span>
          </div>
        </:chart>
        <:table>
          <thead>
            <tr>
              <.th csv={if @laid.kind == :teams, do: "Team", else: "Person"}>
                {if @laid.kind == :teams, do: "Team", else: "Person"}
              </.th>
              <.th :if={@laid.kind == :people} csv="Team">Team</.th>
              <.th :if={@laid.kind == :teams} csv="People" right>People</.th>
              <.th csv="Merged changes" right>Merged changes</.th>
              <.th csv="Token cost" right>Token cost</.th>
              <.th csv="Token cost per merge" right>Token cost per merge</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={lane <- @laid.lanes}>
              <.td csv={lane.label}>{lane.label}</.td>
              <.td :if={@laid.kind == :people} csv={team_label(lane.team)}>
                {team_label(lane.team)}
              </.td>
              <.td :if={@laid.kind == :teams} csv={lane.people} right>{lane.people}</.td>
              <.td csv={lane.merged} right>{lane.merged}</.td>
              <.td csv={lane.spend} places={2} right>{usd(lane.spend)}</.td>
              <.td csv={lane.per_change} places={2} right>
                {lane.per_change && usd(lane.per_change)}
              </.td>
            </tr>
          </tbody>
        </:table>
      </.switch>
    </div>
    """
  end

  # The jitter of a dot keeps the whole dot inside its lane, so the spread
  # shrinks as the dot grows.
  defp place_lane(lane, y, h, x, circles?) do
    cy = y + h / 2

    points =
      for c <- lane.changes do
        lines = lines(c)
        class = size_class(lines)
        r = radius(class)
        size = if lines, do: " · #{count(lines, "line")}", else: " · no line count"

        %{
          x: x.(c.local),
          y: cy + jitter(c.url) * (h / 2 - r - 1),
          r: r,
          class: class,
          url: c.url,
          title:
            "#{short(lane.label)} · #{Calendar.strftime(c.local, "%b %-d")}: ##{c.number} #{c.title}#{size}"
        }
      end

    Map.merge(lane, %{
      cy: cy,
      h: h,
      dots: if(circles?, do: Enum.sort_by(points, &draw_order(&1.class)), else: []),
      paths: if(circles?, do: [], else: sized_paths(points, 2))
    })
  end

  # The end labels of the two lines, at least 12 px apart.
  defp line_labels(spend, merges) do
    end_y = fn line -> if line == [], do: 0, else: List.last(line).y end
    {s, m} = {end_y.(spend), end_y.(merges)}

    {s, m} =
      cond do
        abs(s - m) >= 12 -> {s, m}
        s <= m -> {m - 12, m}
        true -> {s, s - 12}
      end

    [
      {spend, "Token cost", "fill-foreground", s},
      {merges, "Merged changes", "fill-muted-foreground", m}
    ]
  end

  # The most pull requests of a priced session of a change, when more than
  # one: its cost splits across them.
  defp session_note(change) do
    case change |> Map.get(:sessions, []) |> Enum.map(& &1.prs) |> Enum.max(fn -> 1 end) do
      1 -> ""
      n -> ", its session has #{n} pull requests"
    end
  end

  # A change without a line count is a ring: card fill, colored stroke.
  defp dot_style(:unknown, color), do: "fill: var(--card); stroke: #{color}"
  defp dot_style(_class, color), do: "fill: #{color}"

  defp lane_note(%{merged: 0, spend: spend}), do: "0 · #{usd(spend)} in tokens"
  defp lane_note(%{merged: n, per_change: nil}), do: "#{n} merged"
  defp lane_note(%{merged: n, per_change: per}), do: "#{n} · #{usd(per)} each"

  defp lane_title(lane) do
    people = if lane[:people], do: ", #{count(lane.people, "person", "people")}", else: ""

    "#{lane.label}#{people}: #{count(lane.merged, "merged change")}, #{usd(lane.spend)} in token costs" <>
      if(lane.per_change, do: ", #{usd(lane.per_change)} per merge", else: "")
  end

  @doc """
  The cost of the sessions of each merged change, one dot for each change,
  colored by agent, on a log scale. A line for each agent joins the
  average of each bucket. A thin bucket has a hollow point and a dashed
  line to it.
  """
  attr :id, :string, required: true
  attr :changes, :list, required: true
  attr :since, NaiveDateTime, required: true
  attr :until, NaiveDateTime, required: true
  attr :bucket, :string, required: true
  attr :markers, :list, default: [], doc: "`{local time, title}`"

  def cost_dots(assigns) do
    left = 56
    right = 190
    top = 12
    h = 260
    plot_w = @width - left - right
    x = scale_x(assigns.since, assigns.until, left, plot_w)
    priced = Enum.filter(assigns.changes, & &1.cost)
    costs = Enum.map(priced, & &1.cost)
    # The axis starts at $0.01, so a cost under one cent sits on the floor.
    decade = fn v, round -> :math.pow(10, round.(:math.log10(max(v, 0.01)))) end
    lo = decade.(Enum.min(costs, fn -> 1 end), &:math.floor/1)
    hi = max(decade.(Enum.max(costs, fn -> 1 end), &:math.ceil/1), lo * 10)

    y = fn v ->
      top + h -
        (:math.log10(max(v, lo)) - :math.log10(lo)) / (:math.log10(hi) - :math.log10(lo)) * h
    end

    circles? = length(priced) <= @circles
    weekly = weekly(priced, assigns.bucket)

    series =
      for {agent, cs} <- agents(priced) do
        points =
          for p <- weekly[agent] do
            {x1, x2} = span(p.bucket, assigns, x)
            Map.merge(p, %{x: (x1 + x2) / 2, y: y.(p.average)})
          end

        dots =
          for c <- cs do
            %{
              x: x.(c.local),
              y: y.(c.cost),
              url: c.url,
              title:
                "#{agent_label(agent)} · #{Calendar.strftime(c.local, "%b %-d")}: ##{c.number} #{c.title}, cost of its sessions #{usd(c.cost)}#{session_note(c)}"
            }
          end

        %{
          agent: agent,
          color: agent_color(agent),
          dots: if(circles?, do: dots, else: []),
          paths: if(circles?, do: [], else: paths(dots, 16)),
          points: points,
          segments: Enum.zip(points, tl(points ++ [nil])) |> Enum.reject(&is_nil(elem(&1, 1))),
          average: average(cs),
          count: length(cs),
          costs: Enum.map(cs, & &1.cost),
          label_y: List.last(points).y
        }
      end

    series = spread_labels(series, top + h + 10)

    assigns =
      assign(assigns,
        width: @width,
        height: top + h + 30,
        left: left,
        plot_right: @width - right,
        top: top,
        base: top + h,
        series: series,
        circles?: circles?,
        unpriced: length(assigns.changes) - length(priced),
        y_ticks: log_ticks(lo, hi) |> Enum.map(&{y.(&1), money_tick(&1)}),
        ticks: ticks(assigns, x),
        marks: for({t, title} <- assigns.markers, do: {x.(t), title})
      )

    ~H"""
    <div id={@id}>
      <.switch id={@id} label="Session token cost per merge">
        <:chart>
          <GearedWeb.Charts.axes
            x={"Merge time (#{@bucket} intervals)"}
            y="Token cost per pull request (USD, log scale)"
          />
          <GearedWeb.Charts.plot width={@width} height={@height}>
            <g :for={{ty, label} <- @y_ticks}>
              <line x1={@left} x2={@plot_right} y1={ty} y2={ty} class="stroke-border" />
              <text
                x={@left - 6}
                y={ty + 3}
                text-anchor="end"
                font-size="9"
                class="fill-muted-foreground"
              >
                {label}
              </text>
            </g>
            <g :for={{mx, title} <- @marks}>
              <line
                x1={mx}
                x2={mx}
                y1={@top}
                y2={@base}
                class="stroke-muted-foreground"
                stroke-dasharray="3 3"
                pointer-events="none"
              />
              <circle cx={mx} cy={@top} r="3" class="fill-foreground" data-step>
                <title>Change: {title}</title>
              </circle>
            </g>
            <g :for={s <- @series}>
              <circle
                :for={dot <- s.dots}
                cx={dot.x}
                cy={dot.y}
                r="3.5"
                style={"fill: #{s.color}"}
                fill-opacity="0.8"
                class="stroke-card"
                stroke-width="0.8"
                data-step
              >
                <title>{dot.title}</title>
              </circle>
              <path
                :for={d <- s.paths}
                d={d}
                fill="none"
                style={"stroke: #{s.color}"}
                stroke-width="3.6"
                stroke-linecap="round"
                stroke-opacity="0.4"
                pointer-events="none"
              />
            </g>
            <g :for={s <- @series}>
              <line
                :for={{a, b} <- s.segments}
                x1={a.x}
                y1={a.y}
                x2={b.x}
                y2={b.y}
                class="stroke-card"
                stroke-width="5"
                stroke-linecap="round"
                pointer-events="none"
              />
              <line
                :for={{a, b} <- s.segments}
                x1={a.x}
                y1={a.y}
                x2={b.x}
                y2={b.y}
                style={"stroke: #{s.color}"}
                stroke-width="2.5"
                stroke-linecap="round"
                stroke-dasharray={(a.thin? or b.thin?) && "4 3"}
                pointer-events="none"
              />
              <circle
                :for={p <- s.points}
                cx={p.x}
                cy={p.y}
                r="3.5"
                style={
                  if p.thin?, do: "fill: var(--card); stroke: #{s.color}", else: "fill: #{s.color}"
                }
                class={!p.thin? && "stroke-card"}
                stroke-width="1.5"
                data-step
              >
                <title>
                  {agent_label(s.agent)} · {Charts.bucket_label(p.bucket, @bucket)}: {usd(p.average)} average of {count(
                    p.count,
                    "change"
                  )}
                </title>
              </circle>
              <text
                x={@plot_right + 12}
                y={s.label_y}
                font-size="10.5"
                font-weight="600"
                style={"fill: #{s.color}"}
              >
                {agent_label(s.agent)}: {usd(s.average)} average
              </text>
              <text
                x={@plot_right + 12}
                y={s.label_y + 13}
                font-size="10"
                class="fill-muted-foreground"
              >
                {count(s.count, "change")}
              </text>
            </g>
            <text
              :for={{tx, label} <- @ticks}
              x={tx}
              y={@base + 18}
              font-size="9"
              class="fill-muted-foreground"
            >
              {label}
            </text>
          </GearedWeb.Charts.plot>
        </:chart>
        <:table>
          <thead>
            <tr>
              <.th csv="Agent">Agent</.th>
              <.th csv="Merged changes with a price" right>Merged changes</.th>
              <.th csv="Average cost of its sessions" right>Average cost of its sessions</.th>
              <.th csv="Median" right>Median</.th>
              <.th csv="Total" right>Total</.th>
            </tr>
          </thead>
          <tbody>
            <tr :for={s <- @series}>
              <.td csv={agent_label(s.agent)}>{agent_label(s.agent)}</.td>
              <.td csv={s.count} right>{s.count}</.td>
              <.td csv={s.average} places={2} right>{usd(s.average)}</.td>
              <.td csv={Stats.quantile(s.costs, 0.5)} places={2} right>
                {usd(Stats.quantile(s.costs, 0.5))}
              </.td>
              <.td csv={Enum.sum(s.costs)} places={2} right>{usd(Enum.sum(s.costs))}</.td>
            </tr>
          </tbody>
        </:table>
      </.switch>
      <p :if={@unpriced > 0} id={"#{@id}-unpriced"} class="mt-2 text-xs text-muted-foreground">
        {count(@unpriced, "merged change")} {if @unpriced == 1, do: "has", else: "have"} no priced session and {if @unpriced ==
                                                                                                                     1,
                                                                                                                   do:
                                                                                                                     "is",
                                                                                                                   else:
                                                                                                                     "are"} not on the chart.
      </p>
    </div>
    """
  end

  # The end labels of the lines, top to bottom, at least 30 px apart and
  # above `max_y`.
  defp spread_labels(series, max_y) do
    {placed, _} =
      series
      |> Enum.sort_by(& &1.label_y)
      |> Enum.map_reduce(nil, fn s, prev ->
        y = if prev, do: max(s.label_y, prev + 30), else: s.label_y
        {%{s | label_y: min(y, max_y)}, y}
      end)

    placed
  end

  defp log_ticks(lo, hi) do
    Stream.iterate(lo, &(&1 * 10)) |> Enum.take_while(&(&1 <= hi * 1.0001))
  end

  defp money_tick(v) when v >= 1, do: usd_whole(v)
  defp money_tick(v), do: usd(v)

  # x of a local time in [since, until].
  defp scale_x(since, until, left, plot_w) do
    total = max(NaiveDateTime.diff(until, since), 1)

    fn t ->
      d = NaiveDateTime.diff(t, since) |> max(0) |> min(total)
      Float.round(left + d / total * plot_w, 1)
    end
  end

  # The x range of a bucket, cut to the window.
  defp span(b, assigns, x) do
    finish =
      case assigns.bucket do
        "hour" -> NaiveDateTime.add(b, 3600)
        "day" -> NaiveDateTime.add(b, 86_400)
        "week" -> NaiveDateTime.add(b, 7 * 86_400)
      end

    {x.(b), x.(finish)}
  end

  defp line_points(values, format, assigns, x, top, h) do
    raw = Enum.map(assigns.buckets, &Map.get(values, &1, 0))

    for {{b, share}, v} <- Enum.zip(Enum.zip(assigns.buckets, index(raw)), raw) do
      {x1, x2} = span(b, assigns, x)

      %{
        x: Float.round((x1 + x2) / 2, 1),
        y: Float.round(top + h - share * h, 1),
        bucket: b,
        text: format.(v)
      }
    end
  end

  defp points(line), do: Enum.map_join(line, " ", &"#{&1.x},#{&1.y}")

  # About 6 labels at the starts of buckets inside the window.
  defp ticks(assigns, x) do
    starts =
      Stream.iterate(bucket_of(assigns.since, assigns.bucket), &next(&1, assigns.bucket))
      |> Enum.take_while(&(NaiveDateTime.compare(&1, assigns.until) == :lt))
      |> Enum.filter(&(NaiveDateTime.compare(&1, assigns.since) != :lt))

    every = max(1, ceil(length(starts) / 6))

    for {b, i} <- Enum.with_index(starts), rem(i, every) == 0 do
      {x.(b), Charts.bucket_label(b, assigns.bucket)}
    end
  end

  defp next(b, "hour"), do: NaiveDateTime.add(b, 3600)
  defp next(b, "day"), do: NaiveDateTime.add(b, 86_400)
  defp next(b, "week"), do: NaiveDateTime.add(b, 7 * 86_400)

  # The large dots first, so the small dots stay on top and visible. The
  # rings last.
  defp draw_order(:unknown), do: {1, 0}
  defp draw_order(class), do: {0, -class}

  # The paths of the dots of each size class, as `{radius, unknown?, d}`,
  # because the stroke width of a path draws the size of its dots.
  defp sized_paths(points, chunks) do
    points
    |> Enum.group_by(& &1.class)
    |> Enum.sort_by(fn {class, _ps} -> draw_order(class) end)
    |> Enum.flat_map(fn {class, ps} ->
      for d <- paths(ps, chunks), do: {radius(class), class == :unknown, d}
    end)
  end

  # The dots as `chunks` paths of round, almost zero-length strokes, at
  # whole pixels. The chunk of a
  # dot comes from its URL, so neighbors go to different paths and their
  # overlap still darkens.
  defp paths(points, chunks) do
    points
    |> Enum.group_by(&:erlang.phash2(&1.url, chunks))
    |> Enum.map(fn {_chunk, ps} ->
      Enum.map_join(ps, "", &"M#{round(&1.x)} #{round(&1.y)}h.01")
    end)
  end

  # A stable offset in [-1, 1] from the URL, so the dots stay in place.
  defp jitter(url), do: :erlang.phash2(url, 1001) / 500 - 1
end
