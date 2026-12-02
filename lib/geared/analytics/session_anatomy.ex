defmodule Geared.Analytics.SessionAnatomy do
  @moduledoc """
  The anatomy of one session, for the timeline on the session page: one
  time axis with a lane for each kind of activity.

  - The human lanes come from the human segments of `Geared.Analytics.Timing`
    (`Timing.running_end/1`, `Timing.close_at/0`), the same SQL as the human
    hours and the attention flow.
    - Human time: the union of the segments below, so its bars add up to
      the human seconds of the session.
    - Steering, Relaying and Other: the lead-ins, the 15 minutes before
      the first human action of a turn, by the group of the class of the
      turn (`Geared.Analytics.TurnClasses`). The close before a session
      end is Other. A lead-in can overlap the turn before.
    - Agent running: the Agent running segments. The rest of each turn is
      the upper bound, the in-turn time without the cap.
  - Approvals: the decisions by hand, as markers at the decision. The title
    has the wait from the open of the prompt (`Geared.Rollups.prompts/1`),
    when the prompt has a wait time.
  - Tool calls: one lane for each of the most used tools, and one for the
    others. A call runs from its end minus its duration to its end.
  - Subagents: each Claude Code subagent from its start to its stop, and
    each Codex thread of the session from its first row to its last.
  - Commits and the pull requests: commits with the short SHA, and the
    link, the merge, the close and the revert of each pull request. Survival
    at 30 days is a fact of the merge.

  The span runs from the first row of the session, or the start of an
  earlier mark, to its last row or the end of its last mark. A fact after the span, for example a merge on
  the next day, stays in the `later` list, not on the axis.
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.Event
  alias Geared.Analytics.{Timing, TurnClasses}
  alias Geared.Outcomes.PullRequest

  @tool_lanes 6

  @doc """
  The anatomy of a session that the viewer may see: `start` and `finish`,
  the `lanes` in display order, and the facts after the span in `later`.
  Each lane has a `key`, a `label`, a `kind` (`:bars` or `:markers`) and
  its `items`, each with `s` and `f` (a marker has `s == f`) and a `title`
  for the tooltip. Returns nil for a session without rows.
  """
  def build(session_id) do
    events = events(session_id)

    case events do
      [] ->
        nil

      [first | _] ->
        last = List.last(events).time
        turns = turns(session_id, first.time, last)

        lanes =
          human_lanes(turns) ++
            [
              lane("approvals", "Approvals", :markers, approvals(session_id)),
              lane("subagents", "Subagents", :bars, subagents(session_id, events))
            ] ++
            tool_lanes(events) ++ [lane("commits", "Commits", :markers, commits(events))]

        # The span holds every mark: a tool call can start before the first
        # row, and a Codex thread can end after the last row of its session.
        items = for l <- lanes, i <- l.items, do: i
        start = Enum.min([first.time | Enum.map(items, & &1.s)], DateTime)
        finish = Enum.max([last | Enum.map(items, & &1.f)], DateTime)
        {prs, later} = pull_requests(events, start, finish)

        %{
          start: start,
          finish: finish,
          lanes: lanes ++ [lane("pull_requests", "Pull requests", :markers, prs)],
          later: later
        }
    end
  end

  defp lane(key, label, kind, items), do: %{key: key, label: label, kind: kind, items: items}

  # All the rows of the session that are not empty of meaning, in time order.
  defp events(session_id) do
    from(e in Event,
      where: e.session_id == ^session_id and not is_nil(e.kind),
      order_by: [e.time, e.id],
      select: %{time: e.time, kind: e.kind, data: e.data}
    )
    |> Repo.all()
  end

  # The turns of the session with their segments, from the rollup source,
  # so the queued and the stored sessions give the same rows.
  defp turns(session_id, first, last) do
    filters = %{
      since: first,
      until: DateTime.add(last, Enum.max(Timing.band()) + 1),
      teams: :all,
      person: nil,
      agent: nil
    }

    features = Enum.join(TurnClasses.features(), ", ")

    Rollups.all(
      "session_turns",
      filters,
      """
      SELECT interactive, started_at, ended_at, first_action, answer_at,
        #{Timing.running_end()} AS running_end, #{Timing.close_at()} AS close_at, #{features}
      FROM rows WHERE session_id = $9 ORDER BY started_at
      """,
      [session_id]
    )
    |> Enum.map(fn t ->
      Map.new(t, fn
        {k, %NaiveDateTime{} = v} -> {k, DateTime.from_naive!(v, "Etc/UTC")}
        pair -> pair
      end)
    end)
  end

  defp human_lanes(turns) do
    groups = Map.new(turns, &{&1.started_at, &1 |> TurnClasses.classify() |> TurnClasses.group()})
    interactive = Enum.any?(turns, & &1.interactive)

    leads =
      for t <- turns, t.interactive and t.first_action != nil do
        group =
          case groups[t.started_at] do
            "steering" -> "steering"
            "relay" -> "relaying"
            _ -> "other"
          end

        {group, %{s: before(t.first_action), f: t.first_action, title: lead_title(group)}}
      end

    closes =
      for t <- turns, t.interactive and t.close_at != nil do
        {"other", %{s: before(t.close_at), f: t.close_at, title: lead_title("close")}}
      end

    running =
      for t <- turns,
          t.interactive and t.first_action,
          DateTime.compare(t.running_end, t.first_action) == :gt,
          do: %{
            s: t.first_action,
            f: t.running_end,
            title: "Agent running, with a person present"
          }

    # The in-turn time that the cap removes, or the whole turn of an
    # autonomous session.
    uncapped =
      for t <- turns,
          {s, f} <- outside(t),
          DateTime.compare(f, s) == :gt,
          do: %{s: s, f: f, title: "Agent running, upper bound: nobody acted for 15 minutes"}

    by = Enum.group_by(leads ++ closes, &elem(&1, 0), &elem(&1, 1))
    human = union(Enum.map(leads ++ closes, &elem(&1, 1)) ++ running)

    [
      lane("human", "Human time", :bars, human),
      lane("steering", label("steering"), :bars, Map.get(by, "steering", [])),
      lane("relaying", label("relaying"), :bars, Map.get(by, "relaying", [])),
      lane("other", label("other"), :bars, Map.get(by, "other", [])),
      lane("running", label("running"), :bars, running),
      lane("uncapped", "Agent running, upper bound", :bars, uncapped)
    ]
    |> Enum.reject(&(not interactive and &1.key in ~w(human steering relaying other)))
  end

  defp before(at), do: DateTime.add(at, -Timing.away())

  # The union of the segments: overlapping bars merge into one, so each
  # instant counts once.
  defp union(segments) do
    segments
    |> Enum.sort_by(& &1.s, DateTime)
    |> Enum.reduce([], fn
      seg, [last | rest] ->
        if DateTime.compare(seg.s, last.f) == :gt,
          do: [seg, last | rest],
          else: [%{last | f: Enum.max([last.f, seg.f], DateTime)} | rest]

      seg, [] ->
        [seg]
    end)
    |> Enum.reverse()
    |> Enum.map(fn seg ->
      %{
        s: seg.s,
        f: seg.f,
        title: "Human time: #{duration(DateTime.diff(seg.f, seg.s, :millisecond))}"
      }
    end)
  end

  defp label(activity), do: Geared.Analytics.AttentionFlow.activity_label(activity)

  defp lead_title("steering"),
    do: "#{label("steering")}: the 15 minutes before a plan, correction, answer or instruction"

  defp lead_title("relaying"),
    do: "#{label("relaying")}: the 15 minutes before a continue, retry or error paste"

  defp lead_title("other"),
    do: "#{label("other")}: the 15 minutes before another prompt or a decision by hand"

  defp lead_title("close"),
    do: "#{label("other")}: the 15 minutes before the session end"

  # The parts of a turn outside its Agent running segment.
  defp outside(%{interactive: true, first_action: s0, running_end: f0} = t) when not is_nil(s0),
    do: [{t.started_at, s0}, {f0, t.ended_at}]

  defp outside(t), do: [{t.started_at, t.ended_at}]

  defp approvals(session_id) do
    %{rows: rows} =
      Repo.query!(
        "WITH #{Rollups.prompts("session_id = $1")} SELECT time, tool, decision, wait FROM p WHERE decision IS NOT NULL ORDER BY time",
        [session_id]
      )

    for [time, tool, decision, wait] <- rows do
      at = DateTime.from_naive!(time, "Etc/UTC")
      waited = if wait, do: " after a wait of #{duration(wait * 1000)}"
      %{s: at, f: at, title: "#{tool} #{verb(decision)} by hand#{waited}"}
    end
  end

  defp verb("accept"), do: "approved"
  defp verb(_), do: "rejected"

  # Claude Code subagents from their start to their stop, by agent ID, and
  # the Codex threads of the session from their first row to their last.
  defp subagents(session_id, events) do
    runs =
      for e <- events,
          e.kind in ~w(subagent_start subagent_stop) and e.data["agent_id"] != nil,
          do: {e.data["agent_id"], e.time, e.data["agent_type"]}

    # A Codex thread has its own session ID, which is the agent ID of its
    # hooks, so its rows and its hooks give one bar.
    threads =
      from(e in Event,
        join: f in "session_facts",
        on: f.session_id == e.session_id,
        where: f.root == ^session_id and not is_nil(e.kind),
        group_by: [e.session_id],
        select: {e.session_id, min(e.time), max(e.time), max(f.thread_type)}
      )
      |> Repo.all()
      |> Enum.flat_map(fn {id, s, f, type} -> [{id, s, type}, {id, f, type}] end)

    (runs ++ threads)
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.map(fn {id, points} ->
      times = Enum.map(points, &elem(&1, 1))
      type = Enum.find_value(points, &elem(&1, 2)) || "subagent"

      %{
        s: Enum.min(times, DateTime),
        f: Enum.max(times, DateTime),
        title: "#{type} #{String.slice(id, 0, 8)}"
      }
    end)
    |> Enum.sort_by(& &1.s, DateTime)
  end

  # A call ends at the time of its row, and starts its duration earlier.
  defp tool_lanes(events) do
    calls =
      for %{kind: "tool_result", data: d} = e <- events do
        ms = d["duration_ms"] || 0
        ok = if d["success"] == false, do: ", failed", else: ""

        {d["tool"] || "unknown",
         %{
           s: DateTime.add(e.time, -ms, :millisecond),
           f: e.time,
           ms: ms,
           title: "#{d["tool"] || "unknown"}, #{duration(ms)}#{ok}"
         }}
      end

    by_tool = Enum.group_by(calls, &elem(&1, 0), &elem(&1, 1))

    {top, rest} =
      by_tool |> Enum.sort_by(fn {t, cs} -> {-length(cs), t} end) |> Enum.split(@tool_lanes)

    lanes = for {tool, items} <- top, do: lane("tool:#{tool}", tool, :bars, items)
    others = Enum.flat_map(rest, &elem(&1, 1))

    if others == [],
      do: lanes,
      else:
        lanes ++
          [lane("tool:other", "Other tools", :bars, Enum.sort_by(others, & &1.s, DateTime))]
  end

  defp commits(events) do
    for %{kind: "commit", data: d} = e <- events do
      %{
        s: e.time,
        f: e.time,
        title: "Commit #{String.slice(d["sha"] || "", 0, 7)} in #{d["repo"]}"
      }
    end
  end

  # The link of each pull request, and its merge, close and revert. The
  # facts after the span go to `later`.
  defp pull_requests(events, start, finish) do
    links =
      for(%{kind: "pull_request", data: %{"url" => url}} = e <- events, do: {url, e.time})
      |> Enum.uniq_by(&elem(&1, 0))

    prs =
      from(p in PullRequest, where: p.url in ^Enum.map(links, &elem(&1, 0)))
      |> Repo.all()
      |> Map.new(&{&1.url, &1})

    survival = survival(Map.values(prs))

    facts =
      Enum.flat_map(links, fn {url, linked} ->
        name = short(url)
        pr = prs[url]

        [{linked, "#{name} opened"}] ++
          if pr do
            [
              pr.merged_at && {pr.merged_at, "#{name} merged#{survived(pr, survival)}"},
              pr.state == "closed" && pr.closed_at &&
                {pr.closed_at, "#{name} closed without a merge"},
              pr.reverted_at && {pr.reverted_at, "#{name} reverted"}
            ]
            |> Enum.filter(& &1)
          else
            []
          end
      end)

    {inside, after_span} =
      Enum.split_with(facts, fn {at, _} ->
        DateTime.compare(at, start) != :lt and DateTime.compare(at, finish) != :gt
      end)

    {for({at, title} <- inside, do: %{s: at, f: at, title: title}),
     for(
       {at, title} <- Enum.sort_by(after_span, &elem(&1, 0), DateTime),
       do: %{at: at, title: title}
     )}
  end

  defp survival([]), do: %{}

  defp survival(prs) do
    from(s in "pull_request_survival",
      where: s.pull_request_id in ^Enum.map(prs, & &1.id) and s.age_days == 30,
      select: {s.pull_request_id, s.surviving_lines}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp survived(%{id: id, additions: additions}, survival)
       when is_integer(additions) and additions > 0 do
    case survival[id] do
      nil -> ""
      lines -> ", #{round(lines / additions * 100)}% of its lines still there at day 30"
    end
  end

  defp survived(_pr, _survival), do: ""

  defp short(url) do
    case Regex.run(~r{github\.com/([^/]+/[^/]+)/pull/(\d+)}, url) do
      [_, repo, n] -> "#{repo}##{n}"
      _ -> url
    end
  end

  @doc "A duration in milliseconds as text."
  def duration(ms) when ms >= 60_000, do: "#{Float.round(ms / 60_000, 1)} min"
  def duration(ms) when ms >= 1000, do: "#{Float.round(ms / 1000, 1)} s"
  def duration(ms), do: "#{round(ms)} ms"
end
