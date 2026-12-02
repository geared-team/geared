defmodule Geared.Analytics.AttentionFlow do
  @moduledoc """
  Where human hours go, for the attention Sankey (`flow/1`). It uses the
  classes of `Geared.Analytics.TurnClasses` and shows its values for any
  count of human turns. Below `TurnClasses.min_turns/0` turns, the page
  marks a value as low confidence.

  The unit is the human hour of `Geared.Analytics.Timing`, at every stage:

  1. Human hours: the sum over the people of the union of their human
     segments (`Timing.segments/2`), so the source equals
     `Timing.human_seconds/1`.
  2. Activity. The Agent running segment of a turn is Agent running: the
     time inside the turn, until 15 minutes after the last human action.
     The lead-in of a turn, the 15 minutes before its first human action,
     belongs to that action: Steering or Relaying by the group of the
     class of the turn, Other for the neutral classes. The close before a
     session end is Other. A prompt that an agent started has no lead-in.
     A lead-in whose prompt is after the end of the window keeps the class
     of that prompt. The lead-in includes the time that the person reads
     and checks the agent output.
     Relaying comes from the shape of the prompt, so it is a heuristic.
     Approving is not a column: the wait for a permission decision is
     inside a turn, so its time stays inside Agent running. The page shows
     the count of approvals by hand and the measured wait
     (`Geared.Analytics.Permissions.waits/1`).
  3. Session: delivered (a merged agent pull request or a direct push,
     at any time, also through a Codex thread of the session), committed
     only, or no commit.
  4. Outcome: the hours of a delivered session split evenly across its
     deliveries, clean or escaped by the escape rule of their repository
     (`Geared.Outcomes.Deployments.escaped?/2`). Other hours go on as
     "No delivery".

  Parallel sessions: at each instant of a person's human time, the
  activity is the highest of Steering, Relaying, Other and Agent running,
  in that order (Approving would come first). The instant goes to the
  sessions that have this activity at that instant, split evenly. So no
  hour counts twice. The even split of a tie is a guess.

  The flow also gives the in-turn time without the cap of 15 minutes, as
  an upper bound of Agent running, the human hours at each threshold of
  `Timing.band/0` (`Timing.band/2`), and the share of the counted waits
  with an `idle_prompt` notification.

  The flow and each relay band give their count of human turns, so the
  page can mark each one.
  """

  alias Geared.Rollups
  alias Geared.Analytics.{Sankey, Timing, TurnClasses}
  alias Geared.Outcomes.Deployments

  @ranks %{4 => "steering", 3 => "relaying", 2 => "other", 1 => "running"}

  @doc """
  The attention flow of the filters: the classified human `turns`, the
  `chart` in hours, the agent hours of autonomous sessions, the
  `uncapped_hours` of Agent running, the human hours of each threshold of
  the `band`, and the counted `waits` of Claude Code sessions with hooks
  with and without an `idle_prompt`.
  """
  def flow(filters) do
    # The band and the upper bound come from their own queries, one for
    # each item, while the turns load. The band at 15 minutes is the chart
    # total.
    band =
      for item <- [:uncapped | Timing.band() -- [Timing.away()]],
          do: Task.async(fn -> Timing.band(filters, [item]) end)

    %{sessions: sessions} = read = read(filters)
    turns = Enum.sum_by(sessions, fn s -> Enum.count(s.turns, & &1.grp) end)
    {deliveries, committed} = sessions |> Enum.map(& &1.sid) |> outcomes()
    seconds = sweep(sessions)
    chart = chart(seconds, deliveries, committed)

    {uncapped, band} =
      band |> Task.await_many(:infinity) |> Enum.reduce(&Map.merge/2) |> Map.pop(:uncapped)

    # The lead-ins and the closes take every instant that they cover, so
    # the upper bound of Agent running is the union of the whole turns, the
    # lead-ins and the closes, without the time of the lead-ins and closes.
    leads = for {{rank, _}, v} <- seconds, rank > 1, reduce: 0, do: (acc -> acc + v)

    %{
      turns: turns,
      chart: chart,
      autonomous_hours: read.autonomous_seconds / 3600,
      uncapped_hours: (uncapped - leads) / 3600,
      band:
        band |> Map.new(fn {k, v} -> {k, v / 3600} end) |> Map.put(Timing.away(), chart.total),
      waits: read.waits
    }
  end

  # One scan of the turns of the filters gives three kinds of rows:
  #
  # - `tuple`: each distinct feature tuple, as JSON, with a 64-bit hash of
  #   the tuple as its key. Two of a few thousand tuples have the same hash
  #   with a chance of about 1 in 10^12.
  # - `auto`: the agent seconds of the autonomous turns, and the counted
  #   waits in the window of Claude Code sessions with hooks, with and
  #   without an `idle_prompt`.
  # - `session`: each interactive session with the arrays of its turns in
  #   time order, cut at the window, in seconds since the Unix epoch, as in
  #   `Timing.segments/2`: `ls` to `le` is the lead-in, `rs` to `rf` the
  #   Agent running segment and `cs` to `ce` the close. A segment that the
  #   turn does not have is NULL. `k` is the key of the turn when its
  #   prompt is in the window, and `own` its key.
  #
  # The turns of the window include the turns that start up to 30 minutes
  # after its end (`$9` is the end), so a lead-in at the end of the window
  # has its prompt. The segments are cut at the end, and the later turns
  # are not in the window.
  #
  # Each turn gets the group of its class (`grp`, only when the prompt is
  # in the window) and the group of its class for the lead-in (`own`).
  defp read(filters) do
    features = Enum.join(TurnClasses.features(), ", ")
    json = Enum.map_join(TurnClasses.features(), ", ", &"'#{&1}', #{&1}")
    epoch = &"extract(epoch FROM #{&1})::float8"
    away = "interval '#{Timing.away()} seconds'"

    counted =
      "interactive AND answer_at >= $1 AND answer_at < $9 AND #{Timing.wait_end()} IS NOT NULL"

    rows =
      Rollups.all(
        "session_turns",
        filters,
        """
        , x AS MATERIALIZED (
          SELECT session_id, person, interactive, started_at, ended_at, idle_prompt,
            first_action, last_action, next_at, answer_at, #{features},
            hashtextextended(row(#{features})::text, 0) AS key
          FROM rows
        ), t AS (
          SELECT session_id, person, started_at,
            CASE WHEN first_action IS NOT NULL THEN #{epoch.("greatest(first_action - #{away}, $1)")} END AS ls,
            CASE WHEN first_action IS NOT NULL THEN #{epoch.("least(first_action, $9)")} END AS le,
            CASE WHEN first_action IS NOT NULL THEN #{epoch.("greatest(first_action, $1)")} END AS rs,
            #{epoch.("greatest(least(#{Timing.running_end()}, $9), $1)")} AS rf,
            CASE WHEN #{Timing.close_at()} IS NOT NULL THEN #{epoch.("greatest(#{Timing.close_at()} - #{away}, $1)")} END AS cs,
            CASE WHEN #{Timing.close_at()} IS NOT NULL THEN #{epoch.("least(#{Timing.close_at()}, $9)")} END AS ce,
            CASE WHEN started_at >= $1 AND started_at < $9 THEN key END AS k,
            key AS own
          FROM x WHERE interactive
        )
        SELECT 'tuple' AS kind, key, jsonb_build_object(#{json}) AS features, NULL AS sid,
          NULL AS person, NULL::float8[] AS ls, NULL::float8[] AS le, NULL::float8[] AS rs,
          NULL::float8[] AS rf, NULL::float8[] AS cs, NULL::float8[] AS ce,
          NULL::bigint[] AS k, NULL::bigint[] AS own,
          NULL::float8 AS seconds, NULL::bigint AS waits, NULL::bigint AS idle
        FROM (SELECT DISTINCT ON (key) * FROM x) d
        UNION ALL
        SELECT 'auto', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
          coalesce(sum(greatest(#{epoch.("least(ended_at, $9) - greatest(started_at, $1)")}, 0))
            FILTER (WHERE NOT interactive), 0),
          count(*) FILTER (WHERE #{counted} AND idle_prompt IS NOT NULL),
          count(*) FILTER (WHERE #{counted} AND idle_prompt)
        FROM x
        UNION ALL
        SELECT 'session', NULL, NULL, session_id, max(person),
          array_agg(ls ORDER BY started_at), array_agg(le ORDER BY started_at),
          array_agg(rs ORDER BY started_at), array_agg(rf ORDER BY started_at),
          array_agg(cs ORDER BY started_at), array_agg(ce ORDER BY started_at),
          array_agg(k ORDER BY started_at), array_agg(own ORDER BY started_at),
          NULL, NULL, NULL
        FROM t GROUP BY session_id
        """,
        [filters.until],
        lists: true,
        lead_ins: true
      )

    groups =
      for ["tuple", key, json | _] <- rows, into: %{} do
        turn = Map.new(TurnClasses.features(), &{&1, json[Atom.to_string(&1)]})
        {key, turn |> TurnClasses.classify() |> TurnClasses.group()}
      end

    [{seconds, waits, idle}] =
      for ["auto" | rest] <- rows, do: rest |> Enum.take(-3) |> List.to_tuple()

    sessions =
      for ["session", _, _, sid, person, ls, le, rs, rf, cs, ce, k, own | _] <- rows do
        turns =
          [ls, le, rs, rf, cs, ce, k, own]
          |> Enum.zip_with(fn [ls, le, rs, rf, cs, ce, k, own] ->
            %{
              ls: ls,
              le: le,
              rs: rs,
              rf: rf,
              cs: cs,
              ce: ce,
              grp: k && groups[k],
              own: groups[own]
            }
          end)

        %{
          sid: sid,
          who: person || "session:" <> sid,
          person: person && String.downcase(person),
          turns: turns
        }
      end

    %{
      sessions: sessions,
      autonomous_seconds: seconds,
      waits: %{flagged: waits, idle: idle}
    }
  end

  # The sessions in `ids`. Their deliveries at any time: merged agent pull
  # requests through any link of the session or of its Codex threads, and
  # direct pushes, as a map from the session to `{deliveries, escaped}`.
  # And the set of the sessions with a commit. No row of a session is older
  # than its first time, so the links come from that time on (as in
  # `Geared.Analytics.Query.of_sessions/2`).
  defp outcomes(ids) do
    deploy_repos = Deployments.deploy_repos()

    %{rows: [[first]]} =
      Geared.Repo.query!(
        "SELECT min(first_at) FROM session_facts WHERE session_id = ANY($1)",
        [ids]
      )

    %{rows: rows} =
      Geared.Repo.query!(
        """
        WITH ids AS (
          SELECT unnest($1::text[]) AS sid, unnest($1::text[]) AS root
          UNION
          SELECT session_id, root FROM session_facts WHERE root = ANY($1)
        )
        SELECT DISTINCT session_id, NULL, NULL::timestamp, NULL, NULL, false
        FROM session_facts WHERE session_id = ANY($1) AND committed
        UNION ALL
        SELECT l.root, p.repo, p.reverted_at, p.merge_checks, dp.escape, true
        FROM (
          SELECT DISTINCT ids.root, e.data->>'url' AS url
          FROM events e JOIN ids ON ids.sid = e.session_id
          WHERE e.kind = 'pull_request' AND e.time >= $2
        ) l
        JOIN pull_requests p ON p.url = l.url AND p.state = 'merged'
        LEFT JOIN delivery_production dp ON dp.repo = p.repo AND dp.sha = p.merge_commit_sha
        UNION ALL
        SELECT ids.root, d.repo, d.reverted_at, d.checks, dp.escape, true
        FROM direct_deliveries d JOIN ids ON ids.sid = d.session_id
        LEFT JOIN delivery_production dp ON dp.repo = d.repo AND dp.sha = d.sha
        """,
        [ids, first]
      )

    {delivered, committed} = Enum.split_with(rows, &List.last/1)

    deliveries =
      delivered
      |> Enum.group_by(&hd/1, fn [_, repo, reverted_at, checks, escape, _] ->
        %{repo: repo, reverted_at: reverted_at, checks: checks, escape: escape}
      end)
      |> Map.new(fn {id, ds} ->
        {id, {length(ds), Enum.count(ds, &Deployments.escaped?(&1, deploy_repos))}}
      end)

    {deliveries, MapSet.new(committed, &hd/1)}
  end

  @doc """
  The priority sweep over sessions with turns: the seconds of each
  activity rank and session, as a map `{rank, sid} => seconds`. A session
  is `%{sid: sid, who: person, turns: turns}`, and a turn is `%{ls: ls,
  le: le, rs: rs, rf: rf, cs: cs, ce: ce, own: group}`, in seconds. A
  segment that the turn does not have has a nil start.

  Each turn gives up to three segments of its person: the lead-in `ls` to
  `le` (rank 4 to 2 by the group of the class of the turn), Agent running
  `rs` to `rf` (rank 1) and the close `cs` to `ce` (rank 2). At each
  instant, the time goes to the highest rank, split evenly across the
  sessions with a segment of that rank. The segments of one session can
  overlap, for example a lead-in and the turn before, and the session
  then counts once. The people are independent, so they run in parallel.
  """
  def sweep(sessions) do
    sessions
    |> Enum.group_by(& &1.who)
    |> Task.async_stream(
      fn {_, ss} ->
        ss
        |> Enum.flat_map(fn s -> Enum.flat_map(s.turns, &segments(&1, s.sid)) end)
        |> Enum.sort()
        |> sweep_person(%{})
      end,
      ordered: false,
      timeout: :infinity
    )
    |> Enum.reduce(%{}, fn {:ok, seconds}, acc -> Map.merge(acc, seconds) end)
  end

  defp segments(t, sid) do
    for {a, b, rank} <- [{t.ls, t.le, rank(t.own)}, {t.rs, t.rf, 1}, {t.cs, t.ce, 2}],
        a != nil and b > a,
        event <- [{a, :start, rank, sid}, {b, :stop, rank, sid}],
        do: event
  end

  defp rank("steering"), do: 4
  defp rank("relay"), do: 3
  defp rank(_), do: 2

  # The time from one change point to the next goes to the segments that
  # are active after all the events of the first point.
  defp sweep_person(events, acc) do
    {_, _, acc} =
      Enum.reduce(events, {nil, %{}, acc}, fn {x, edge, rank, sid}, {last, active, acc} ->
        acc = if last && x > last, do: credit(active, x - last, acc), else: acc

        active =
          case edge do
            :start -> Map.update(active, rank, [sid], &[sid | &1])
            :stop -> Map.update!(active, rank, &List.delete(&1, sid))
          end

        {x, active, acc}
      end)

    acc
  end

  defp credit(active, len, acc) do
    case Enum.find([4, 3, 2, 1], &(Map.get(active, &1, []) != [])) do
      nil ->
        acc

      top ->
        sids = Enum.uniq(active[top])
        share = len / length(sids)
        Enum.reduce(sids, acc, &Map.update(&2, {top, &1}, share, fn v -> v + share end))
    end
  end

  @activities %{
    "steering" => TurnClasses.group_label("steering"),
    "relaying" => TurnClasses.group_label("relay"),
    "other" => TurnClasses.group_label("neutral"),
    "running" => "Agent running"
  }

  @doc "The plain name of an activity of the flow (`steering`, `relaying`, `other`, `running`)."
  def activity_label(activity), do: Map.fetch!(@activities, activity)

  @nodes %{
    "delivered" => {"Delivered sessions", :neutral},
    "committed" => {"Committed only", :neutral},
    "none" => {"No commit", :neutral},
    "clean" => {"Clean delivery", :neutral},
    "escaped" => {"Reverted or failed delivery", :waste},
    "no_delivery" => {"No delivery", :carry}
  }

  @order ~w(steering relaying other running delivered committed none clean escaped no_delivery)

  # The Sankey in hours from the seconds of `sweep/1`.
  defp chart(seconds, deliveries, committed) do
    paths =
      seconds
      |> Enum.flat_map(fn {{rank, sid}, secs} ->
        activity = @ranks[rank]
        hours = secs / 3600

        case deliveries[sid] do
          {n, k} ->
            [
              {["human", activity, "delivered", "clean"], hours * (n - k) / n},
              {["human", activity, "delivered", "escaped"], hours * k / n}
            ]

          nil ->
            cat = if MapSet.member?(committed, sid), do: "committed", else: "none"
            [{["human", activity, cat, "no_delivery"], hours}]
        end
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {keys, hours} -> {keys, Enum.sum(hours)} end)

    Sankey.build(paths, ["Human hours", "Activity", "Session", "Outcome"], fn
      0, _ -> %{label: "Human hours"}
      1, key -> %{label: @activities[key], rank: index(key)}
      _, key -> %{label: elem(@nodes[key], 0), tone: elem(@nodes[key], 1), rank: index(key)}
    end)
  end

  defp index(key), do: Enum.find_index(@order, &(&1 == key))
end
