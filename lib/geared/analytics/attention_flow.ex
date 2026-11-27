defmodule Geared.Analytics.AttentionFlow do
  @moduledoc """
  Where human hours go, for the attention Sankey, and the Slip of the
  sessions that delivered, by their relay share. Both use the classes of
  `Geared.Analytics.TurnClasses`, so both follow its privacy rules.

  The unit is the human hour of `Geared.Analytics.Timing`, at every stage:

  1. Human hours: the sum over the people of the union of their human
     intervals, so the source equals `Timing.human_seconds/1`.
  2. Activity. The time inside a turn is Agent running. The wait after a
     turn, when it is 15 minutes or less, belongs to the next prompt:
     Steering or Relaying by the group of its class, Other for the neutral
     and the excluded classes, and for a wait whose next prompt is after
     the end of the window. The wait includes the time that the person
     reads and checks the agent output. Relaying comes from the shape of
     the prompt, so it is a heuristic. Approving has no time yet, because
     Geared collects no time blocked on an approval. Its time stays inside
     Agent running, and the page shows the count of approvals by hand.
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
  hour counts twice.

  The minimum group (`Geared.Analytics.Privacy.withheld/2`) applies to the
  people and the turns of the filters, and to each relay band.
  """

  alias Geared.Rollups
  alias Geared.Analytics.{Privacy, Sankey, TurnClasses}
  alias Geared.Outcomes.Deployments

  @ranks %{4 => "steering", 3 => "relaying", 2 => "other", 1 => "running"}

  @doc """
  The attention flow of the filters: `withheld` (nil, `:people` or
  `:turns`), and when it is nil, the `chart` in hours, the `approvals` by
  hand, the agent hours of autonomous sessions and the relay `bands`.
  """
  def flow(filters) do
    %{sessions: sessions} = read = read(filters)
    in_window = for s <- sessions, t <- s.turns, t.grp, do: s.person

    people = in_window |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()

    case Privacy.withheld(people, length(in_window)) do
      nil ->
        {deliveries, committed} = sessions |> Enum.map(& &1.sid) |> outcomes()

        %{
          withheld: nil,
          chart: sessions |> sweep() |> chart(deliveries, committed),
          approvals: read.approvals,
          autonomous_hours: read.autonomous_seconds / 3600,
          bands: bands(sessions, deliveries)
        }

      withheld ->
        %{withheld: withheld}
    end
  end

  # One scan of the turns of the filters gives three kinds of rows:
  #
  # - `tuple`: each distinct feature tuple, as JSON, with a 64-bit hash of
  #   the tuple as its key. Two of a few thousand tuples have the same hash
  #   with a chance of about 1 in 10^12.
  # - `auto`: the agent seconds of the autonomous turns, and the approvals
  #   by hand in the interactive turns with a prompt in the window.
  # - `session`: each interactive session with the arrays of its turns in
  #   time order, cut at the window, in seconds since the Unix epoch: `s`
  #   to `e` is the turn, `e` to `h` the wait after it. `k` is the key of
  #   the turn, `nk` the key of the next prompt when that prompt ends the
  #   wait, and `w` whether the prompt is in the window.
  #
  # Each turn gets the group of its class (`grp`, only when the prompt is
  # in the window) and the group of the next prompt (`next`).
  defp read(filters) do
    features = Enum.join(TurnClasses.features(), ", ")
    json = Enum.map_join(TurnClasses.features(), ", ", &"'#{&1}', #{&1}")
    epoch = &"extract(epoch FROM #{&1})::float8"

    rows =
      Rollups.all(
        "session_turns",
        filters,
        """
        , x AS MATERIALIZED (
          SELECT session_id, person, interactive, started_at, ended_at, human_end, approvals,
            #{features}, hashtextextended(row(#{features})::text, 0) AS key
          FROM rows
        ), t AS (
          SELECT session_id, person, started_at, key,
            #{epoch.("greatest(started_at, $1)")} AS s,
            #{epoch.("greatest(least(ended_at, $2), $1)")} AS e,
            #{epoch.("least(human_end, $2)")} AS h,
            CASE WHEN lead(started_at) OVER w = human_end THEN lead(key) OVER w END AS nk,
            started_at >= $1 AS w
          FROM x WHERE interactive
          WINDOW w AS (PARTITION BY session_id ORDER BY started_at)
        )
        SELECT 'tuple' AS kind, key, jsonb_build_object(#{json}) AS features, NULL AS sid,
          NULL AS person, NULL::float8[] AS s, NULL::float8[] AS e, NULL::float8[] AS h,
          NULL::bigint[] AS k, NULL::bigint[] AS nk, NULL::boolean[] AS w,
          NULL::float8 AS seconds, NULL::bigint AS approvals
        FROM (SELECT DISTINCT ON (key) * FROM x) d
        UNION ALL
        SELECT 'auto', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL,
          coalesce(sum(greatest(#{epoch.("least(ended_at, $2) - greatest(started_at, $1)")}, 0))
            FILTER (WHERE NOT interactive), 0),
          coalesce(sum(approvals) FILTER (WHERE interactive AND started_at >= $1), 0)
        FROM x
        UNION ALL
        SELECT 'session', NULL, NULL, session_id, max(person),
          array_agg(s ORDER BY started_at), array_agg(e ORDER BY started_at),
          array_agg(h ORDER BY started_at), array_agg(key ORDER BY started_at),
          array_agg(nk ORDER BY started_at), array_agg(w ORDER BY started_at), NULL, NULL
        FROM t GROUP BY session_id
        """,
        [],
        lists: true
      )

    groups =
      for ["tuple", key, json | _] <- rows, into: %{} do
        turn = Map.new(TurnClasses.features(), &{&1, json[Atom.to_string(&1)]})
        {key, turn |> TurnClasses.classify() |> TurnClasses.group()}
      end

    [{seconds, approvals}] =
      for ["auto" | rest] <- rows, do: rest |> Enum.take(-2) |> List.to_tuple()

    sessions =
      for ["session", _, _, sid, person, s, e, h, k, nk, w | _] <- rows do
        turns =
          [s, e, h, k, nk, w]
          |> Enum.zip_with(fn [s, e, h, k, nk, w] ->
            %{s: s, e: e, h: h, grp: if(w, do: groups[k]), next: nk && groups[nk]}
          end)

        %{
          sid: sid,
          who: person || "session:" <> sid,
          person: person && String.downcase(person),
          turns: turns
        }
      end

    %{sessions: sessions, autonomous_seconds: seconds, approvals: approvals}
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
  is `%{sid: sid, who: person, turns: turns}`, and a turn is `%{s: s, e: e,
  h: h, next: group}`, in seconds.

  Each turn gives two segments of its person: the turn `s` to `e`
  (Agent running, rank 1) and the wait `e` to `h` (rank 4 to 2 by the group of
  the next prompt). At each instant, the time goes to the highest rank,
  split evenly across the sessions with a segment of that rank. The
  segments of one session never overlap.
  """
  def sweep(sessions) do
    sessions
    |> Enum.group_by(& &1.who)
    |> Enum.reduce(%{}, fn {_, ss}, acc ->
      ss
      |> Enum.flat_map(fn s -> Enum.flat_map(s.turns, &segments(&1, s.sid)) end)
      |> Enum.sort()
      |> sweep_person(acc)
    end)
  end

  defp segments(t, sid) do
    for {a, b, rank} <- [{t.s, t.e, 1}, {t.e, t.h, rank(t.next)}],
        b > a,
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
        sids = active[top]
        share = len / length(sids)
        Enum.reduce(sids, acc, &Map.update(&2, {top, &1}, share, fn v -> v + share end))
    end
  end

  @activities %{
    "steering" => "Steering",
    "relaying" => "Relaying",
    "other" => "Other",
    "running" => "Agent running"
  }

  @nodes %{
    "delivered" => {"Delivered sessions", :neutral},
    "committed" => {"Committed only", :neutral},
    "none" => {"No commit", :neutral},
    "clean" => {"Clean delivery", :neutral},
    "escaped" => {"Escaped delivery", :waste},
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

  @bands [
    {"low", "Under 10%"},
    {"mid", "10% to 30%"},
    {"high", "30% or more"},
    {"none", "No steering or relay turns"}
  ]

  # The Slip of the sessions that delivered, by the relay share of their
  # turns in the window: relay turns over steering and relay turns. Each
  # band has its deliveries, its escapes, and nil or the reason that the
  # minimum group withholds it. When one band with sessions is withheld, all
  # are, so no band comes from a subtraction.
  defp bands(sessions, deliveries) do
    rows =
      sessions
      |> Enum.flat_map(fn s ->
        groups = for t <- s.turns, t.grp, do: t.grp

        case deliveries[s.sid] do
          {n, k} when groups != [] -> [{band(groups), n, k, s.person, length(groups)}]
          _ -> []
        end
      end)
      |> Enum.group_by(&elem(&1, 0))
      |> Map.new(fn {band, ss} ->
        {band,
         %{
           deliveries: Enum.sum_by(ss, &elem(&1, 1)),
           escaped: Enum.sum_by(ss, &elem(&1, 2)),
           people:
             ss |> Enum.map(&elem(&1, 3)) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length(),
           turns: Enum.sum_by(ss, &elem(&1, 4))
         }}
      end)

    withheld = rows |> Map.values() |> Enum.find_value(&Privacy.withheld(&1.people, &1.turns))

    for {key, label} <- @bands, row = rows[key] do
      %{
        band: key,
        label: label,
        withheld: withheld,
        deliveries: if(is_nil(withheld), do: row.deliveries),
        escape: if(is_nil(withheld), do: row.escaped / row.deliveries)
      }
    end
  end

  defp band(groups) do
    relay = Enum.count(groups, &(&1 == "relay"))
    classified = Enum.count(groups, &(&1 in ["steering", "relay"]))

    cond do
      classified == 0 -> "none"
      relay / classified < 0.1 -> "low"
      relay / classified < 0.3 -> "mid"
      true -> "high"
    end
  end
end
