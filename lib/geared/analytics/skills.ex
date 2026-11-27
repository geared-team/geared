defmodule Geared.Analytics.Skills do
  @moduledoc """
  The skills of Claude Code: which skills people have installed, which
  skills they use, and how the sessions that use a skill compare with
  other sessions of the same teams.

  - Installed: the Geared client sends the names and scopes of the skills
    in `.claude/skills` and `~/.claude/skills` at each session start
    (`Geared.Ingest.Hook.installed_skills/1`). A person has a skill
    installed in a window when a session start of the window lists it.
    Only people with a list-form session start count, so an older client
    does not make a skill look unused.
  - Used: a session used a skill when Claude Code reported a run of it: a
    `skill_activated` event, a Skill tool call with the skill name, or a
    slash command of a person or a project (`command_source` is `custom`)
    with the name of a skill in the lists. A custom command that is not a
    skill (`.claude/commands`) has the same source, so a command counts only
    when the lists have its name. A session counts once for each skill, so one run
    that Claude Code reports three ways counts once. A slash command reports
    the folder name of a skill, so a folder name maps to the skill name of
    the lists when one skill has that folder.
  - Unnamed runs: without OTEL_LOG_TOOL_DETAILS=1, Claude Code sends a
    placeholder instead of the name of a skill of a person or a plugin.
    These runs have no skill, and the page counts them.
  - Window rows come from the rollups to the hour. The trend and the
    lifecycle read the last #{13} weeks before the end of the window. A week
    is 7 days back from the end of the window.

  The minimum group (`Geared.Analytics.Privacy`) applies three times. A
  team column of the adoption grid follows the rule of a breakdown by
  team. A skill row shows only when the people who installed or used the
  skill are a large enough group for the viewer. A week of the trend
  shows only when its total over the teams may show.

  Impact compares the interactive Claude Code sessions of the window that
  used a skill with the sessions of the same teams that did not. Each team
  of the comparison sessions has the weight of its share of the skill
  sessions, so a skill that one team uses more is not compared with the
  mix of all teams. The metrics are those of the overview, for each
  session: Leverage (deliveries per human hour), Cost (spend per delivery)
  and Slip (the escape rate of the deliveries). A delivery is a merged
  pull request with the session as its first link, or a direct push of the
  session, in the window. Each metric shows only with at least
  #{30} sessions and #{10} deliveries on each side. The bands are 90%
  intervals: the delta method for the two ratios, and Newcombe's method
  with Wilson intervals for the escape rate. Sessions with a skill differ in
  their task too, so the page states what Geared observed, not a cause.

  The cost of each skill (`cost/5`) shows next to a verdict from its
  impact (`verdict/2`).
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.{Prices, SessionFacts}
  alias Geared.Analytics.{Context, Privacy}
  alias Geared.Ingest.Normalize
  alias Geared.Outcomes.{Deployments, DirectDelivery, PullRequest}

  @weeks 13
  @trend_weeks 8
  @min_sessions 30
  @min_deliveries 10
  @week 7 * 86_400
  @result_text_bytes 1_000
  @z 1.645

  def weeks, do: @weeks
  def trend_weeks, do: @trend_weeks
  def min_sessions, do: @min_sessions
  def min_deliveries, do: @min_deliveries

  @doc """
  Everything that the skills page shows for the filters. `aggregates` is
  nil when the view of the filters is withheld (`Privacy.withheld?/1`):
  then only the rows of the people whom the viewer may see remain.
  """
  def page(filters) do
    long = %{filters | since: DateTime.add(filters.until, -@weeks * @week)}
    installed = installed(long)
    aliases = aliases(installed)
    listed = for i <- installed, i.name, into: MapSet.new(), do: i.name

    {used, unnamed} =
      long
      |> used()
      |> Enum.map(&canonical(&1, aliases))
      |> Enum.filter(&(&1.via == "tool" or MapSet.member?(listed, &1.skill)))
      |> split_unnamed()

    window_used = Enum.filter(used, &in_window?(&1.last, filters))
    window_installed = Enum.filter(installed, &in_window?(&1.last, filters))
    visible = Privacy.visible(filters)

    aggregates =
      unless Privacy.withheld?(filters) do
        rows =
          skill_rows(window_installed, window_used, used, installed, active_weeks(long), filters)

        shown = for r <- rows, not r.withheld, do: r.name
        team_people = Privacy.team_people(filters)
        impact = impact(filters, window_used, shown, visible)

        %{
          skills: rows,
          reporting: window_installed |> Enum.map(& &1.person) |> people() |> length(),
          active: team_people |> Map.values() |> Enum.concat() |> people() |> length(),
          unnamed:
            unnamed
            |> Enum.filter(&in_window?(&1.last, filters))
            |> Enum.map(& &1.session_id)
            |> Enum.uniq()
            |> length(),
          heatmap: heatmap(window_used, shown, team_people, visible),
          impact: impact,
          cost: cost(filters, aliases, Enum.reject(rows, & &1.withheld), impact)
        }
      end

    %{aggregates: aggregates, people: person_rows(window_installed, window_used, visible)}
  end

  defp in_window?(last, filters),
    do: DateTime.compare(last, Rollups.floor_hour(filters.since)) != :lt

  defp people(list), do: list |> Enum.reject(&is_nil/1) |> Enum.uniq()

  ## Installed

  @doc """
  The installed skills in the filters, from `session_skills`: one row for
  each team, person and skill, with the first and the last session start
  that listed it. A person whose session starts listed no skill has a row
  with a nil name. The rows of each person collapse to their distinct
  lists before the lists open, because a person sends the same list at
  most session starts.
  """
  def installed(filters) do
    teams = if filters.teams == :all, do: nil, else: filters.teams

    Repo.query!(
      """
      WITH c AS MATERIALIZED (
        SELECT session_id, time, list FROM session_skills WHERE time >= $1 AND time < $2
      ), f AS (#{SessionFacts.merged_sql("SELECT session_id FROM c")}),
      g AS (
        SELECT coalesce(f.otel_team, f.team) AS team, coalesce(f.otel_person, f.person) AS person,
          c.list, min(c.time) AS first, max(c.time) AS last
        FROM c JOIN f USING (session_id)
        WHERE f.agent = 'claude_code'
          AND ($3::text[] IS NULL OR coalesce(f.otel_team, f.team) = ANY($3))
          AND ($4::text IS NULL OR coalesce(f.otel_person, f.person) = $4)
        GROUP BY 1, 2, 3
      ), l AS (
        SELECT DISTINCT ON (list) list, skills FROM session_skills
        WHERE time >= $1 AND time < $2 AND list IN (SELECT list FROM g)
      )
      SELECT team, person, s->>'name', s->>'scope', s->>'folder', min(first), max(last)
      FROM g JOIN l USING (list) LEFT JOIN LATERAL jsonb_array_elements(l.skills) s ON true
      GROUP BY 1, 2, 3, 4, 5
      """,
      [filters.since, filters.until, teams, filters[:person]]
    ).rows
    |> Enum.map(fn [team, person, name, scope, folder, first, last] ->
      %{
        team: team,
        person: person,
        name: name,
        scope: scope,
        folder: folder,
        first: utc(first),
        last: utc(last)
      }
    end)
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(%DateTime{} = t), do: t

  # A folder name maps to the skill name of the lists, when the folder
  # belongs to exactly one name.
  defp aliases(installed) do
    installed
    |> Enum.filter(& &1.folder)
    |> Enum.group_by(& &1.folder, & &1.name)
    |> Enum.flat_map(fn {folder, names} ->
      case Enum.uniq(names) do
        [name] -> [{folder, name}]
        _ -> []
      end
    end)
    |> Map.new()
  end

  ## Used

  @doc """
  The runs of skills in the filters: one row for each session, skill and
  week back from the end of the window (`ago`, 0 for the last 7 days), with
  the first and the last hour, and `via`: `tool` for a `skill_activated`
  event or a Skill tool call, `command` for a slash command. A run without
  a name has a nil skill.
  """
  def used(filters) do
    ago = "floor(extract(epoch FROM $2::timestamp - %s) / #{@week})::int"

    tools =
      Rollups.all(
        "session_hour_tools",
        filters,
        """
        SELECT session_id, team, person, skill, #{String.replace(ago, "%s", "hour")} AS ago,
          min(hour) AS first, max(hour) AS last, 'tool' AS via
        FROM rows WHERE tool = 'Skill'
        GROUP BY 1, 2, 3, 4, 5
        """
      )

    commands =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT session_id, team, person, command_name AS skill,
          #{String.replace(ago, "%s", "started_at")} AS ago,
          min(started_at) AS first, max(started_at) AS last, 'command' AS via
        FROM rows WHERE command_source = 'custom' AND started_at >= $1 AND started_at < $2
        GROUP BY 1, 2, 3, 4, 5
        """
      )

    Enum.map(tools ++ commands, fn r ->
      %{r | skill: Normalize.skill_name(r.skill), first: utc(r.first), last: utc(r.last)}
    end)
  end

  defp canonical(row, aliases), do: %{row | skill: Map.get(aliases, row.skill, row.skill)}

  defp split_unnamed(rows), do: Enum.split_with(rows, & &1.skill)

  # The distinct people of each team for each week back from the end.
  defp active_weeks(filters) do
    Rollups.all(
      "session_hours",
      filters,
      """
      SELECT team, floor(extract(epoch FROM $2::timestamp - first) / #{@week})::int AS ago,
        coalesce(array_agg(DISTINCT person) FILTER (WHERE person IS NOT NULL), '{}') AS people
      FROM rows WHERE first IS NOT NULL GROUP BY 1, 2
      """
    )
    |> Enum.group_by(& &1.ago, &{&1.team, &1.people})
    |> Map.new(fn {ago, teams} -> {ago, Map.new(teams)} end)
  end

  ## Skill rows

  defp skill_rows(installed, used, long_used, long_installed, weeks, filters) do
    visible = Privacy.visible(filters)
    installers = installed |> Enum.filter(& &1.name) |> Enum.group_by(& &1.name)
    users = Enum.group_by(used, & &1.skill)
    long_users = Enum.group_by(long_used, & &1.skill)
    long_installers = long_installed |> Enum.filter(& &1.name) |> Enum.group_by(& &1.name)

    trend_weeks =
      for ago <- (@trend_weeks - 1)..0//-1 do
        teams = Map.get(weeks, ago, %{})

        {ago,
         if(Privacy.total_shown?(teams, visible),
           do: teams |> Map.values() |> Enum.concat() |> people() |> length()
         )}
      end

    (Map.keys(installers) ++ Map.keys(users))
    |> Enum.uniq()
    |> Enum.map(fn name ->
      ins = Map.get(installers, name, [])
      use = Map.get(users, name, [])
      installed_people = ins |> Enum.map(& &1.person) |> people()
      used_people = use |> Enum.map(& &1.person) |> people()
      runs = Map.get(long_users, name, [])

      by_week =
        runs |> Enum.group_by(& &1.ago, & &1.person) |> Map.new(fn {k, v} -> {k, people(v)} end)

      firsts =
        Enum.map(runs, & &1.first) ++ Enum.map(Map.get(long_installers, name, []), & &1.first)

      peak =
        by_week
        |> Enum.max_by(fn {ago, ps} -> {length(ps), -ago} end, fn -> nil end)

      %{
        name: name,
        scopes: ins |> Enum.map(& &1.scope) |> Enum.uniq() |> Enum.sort(),
        installed: length(installed_people),
        used: length(used_people),
        sessions: use |> Enum.map(& &1.session_id) |> Enum.uniq() |> length(),
        withheld: not Privacy.large_enough?(installed_people ++ used_people, visible),
        first_seen: Enum.min(firsts, DateTime, fn -> nil end),
        last_used: runs |> Enum.map(& &1.last) |> Enum.max(DateTime, fn -> nil end),
        peak_week: if(peak, do: week_start(filters.until, elem(peak, 0))),
        peak_people: if(peak, do: length(elem(peak, 1)), else: 0),
        trend:
          for {ago, active} <- trend_weeks do
            if active && active > 0, do: length(Map.get(by_week, ago, [])) / active
          end
      }
    end)
    |> Enum.sort_by(&{-&1.used, -&1.installed, &1.name})
  end

  defp week_start(until, ago), do: DateTime.add(until, -(ago + 1) * @week)

  ## Adoption grid

  # Each team of the view, with the share of its active people who used
  # each skill. Small teams follow `Privacy.breakdown/4`.
  defp heatmap(used, shown, people, visible) do
    users = used |> Enum.filter(&(&1.skill in shown)) |> Enum.group_by(& &1.team)

    row = fn team, actives, runs ->
      %{
        team: team,
        active: length(people(actives)),
        shares:
          runs
          |> Enum.group_by(& &1.skill, & &1.person)
          |> Map.new(fn {skill, ps} -> {skill, length(people(ps))} end)
      }
    end

    rows =
      people
      |> Enum.sort_by(fn {team, _} -> team || "~" end)
      |> Enum.map(fn {team, actives} -> row.(team, actives, Map.get(users, team, [])) end)

    other = fn small ->
      row.(
        nil,
        small |> Enum.flat_map(&Map.get(people, &1, [])),
        small |> Enum.flat_map(&Map.get(users, &1, []))
      )
    end

    {rows, _total_shown?} = Privacy.breakdown(rows, people, other, visible)
    rows
  end

  ## Impact

  @doc """
  The comparison of each skill in `shown`: the interactive Claude Code
  sessions of the window that used the skill against the sessions of the
  same teams that did not (see the module doc).
  """
  def impact(filters, used, shown, visible) do
    skills_of =
      used
      |> Enum.group_by(& &1.session_id, & &1.skill)
      |> Map.new(fn {k, v} -> {k, MapSet.new(v)} end)

    sessions = sessions(filters, skills_of)
    by_team = Enum.group_by(sessions, & &1.team)

    by_skill =
      for s <- sessions, skill <- s.skills, reduce: %{} do
        acc -> Map.update(acc, skill, [s], &[s | &1])
      end

    shown
    |> Enum.map(&compare(&1, Map.get(by_skill, &1, []), by_team, visible))
    |> Enum.sort_by(&(-&1.sessions))
  end

  # `with` are the sessions that used the skill. The comparison sessions
  # are the other sessions of their teams. A team without other sessions
  # drops out.
  defp compare(skill, with, by_team, visible) do
    counts = Enum.frequencies_by(with, & &1.team)
    sizes = Map.new(counts, fn {team, n} -> {team, length(by_team[team]) - n} end)
    treated = for s <- with, sizes[s.team] > 0, do: {s, 1.0}
    comparable = sizes |> Map.values() |> Enum.sum()

    control =
      if length(treated) >= @min_sessions and comparable >= @min_sessions do
        for {team, n} <- counts,
            s <- by_team[team],
            not MapSet.member?(s.skills, skill),
            do: {s, n / sizes[team]}
      else
        []
      end

    deliveries = fn group -> Enum.sum_by(group, fn {s, _} -> s.deliveries end) end

    enough? =
      control != [] and
        Privacy.large_enough?(Enum.map(treated, &elem(&1, 0).person), visible) and
        Privacy.large_enough?(Enum.map(control, &elem(&1, 0).person), visible) and
        deliveries.(treated) >= @min_deliveries and deliveries.(control) >= @min_deliveries

    %{
      skill: skill,
      sessions: length(treated),
      comparable: comparable,
      leverage: if(enough?, do: relative(treated, control, & &1.deliveries, & &1.hours)),
      cost: if(enough?, do: relative(treated, control, & &1.cost, & &1.deliveries)),
      slip: if(enough?, do: rate_difference(treated, control))
    }
  end

  # A ratio of sums over weighted sessions, and its variance by the delta
  # method.
  defp ratio(group, num, den) do
    total = Enum.sum_by(group, fn {s, w} -> w * den.(s) end)

    if total > 0 do
      r = Enum.sum_by(group, fn {s, w} -> w * num.(s) end) / total
      var = Enum.sum_by(group, fn {s, w} -> w * w * (num.(s) - r * den.(s)) ** 2 end) / total ** 2
      {r, var}
    end
  end

  # The skill sessions against the comparison sessions, as a share above
  # (positive) or below the comparison value, with a 90% band.
  defp relative(treated, control, num, den) do
    with {rt, vt} <- ratio(treated, num, den),
         {rc, vc} when rc > 0 <- ratio(control, num, den) do
      d = rt / rc - 1
      se = :math.sqrt(vt / rc ** 2 + rt ** 2 * vc / rc ** 4)
      %{value: rt, comparison: rc, difference: d, low: d - @z * se, high: d + @z * se}
    else
      _ -> nil
    end
  end

  # The escape rate of the skill sessions minus that of the comparison
  # sessions, in shares, with a 90% band by Newcombe's method.
  defp rate_difference(treated, control) do
    count = fn group, f -> Enum.sum_by(group, fn {s, w} -> w * f.(s) end) end
    {nt, nc} = {count.(treated, & &1.deliveries), count.(control, & &1.deliveries)}
    {pt, pc} = {count.(treated, & &1.escapes) / nt, count.(control, & &1.escapes) / nc}
    {lt, ut} = wilson(pt, nt)
    {lc, uc} = wilson(pc, nc)
    d = pt - pc

    %{
      value: pt,
      comparison: pc,
      difference: d,
      low: d - :math.sqrt((pt - lt) ** 2 + (uc - pc) ** 2),
      high: d + :math.sqrt((ut - pt) ** 2 + (pc - lc) ** 2)
    }
  end

  @doc "The Wilson score interval of a share `p` of `n` trials, at 90%."
  def wilson(p, n) do
    z2 = @z * @z
    center = (p + z2 / (2 * n)) / (1 + z2 / n)
    half = @z * :math.sqrt(p * (1 - p) / n + z2 / (4 * n * n)) / (1 + z2 / n)
    {center - half, center + half}
  end

  # The interactive main Claude Code sessions of the window, with their
  # cost, human hours, deliveries and escapes, and the skills they used.
  defp sessions(filters, skills_of) do
    rows =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT session_id, max(team) AS team, max(person) AS person, coalesce(sum(cost), 0) AS cost
        FROM rows WHERE agent = 'claude_code' AND interactive AND session_id = root
        GROUP BY session_id
        """
      )

    hours =
      Rollups.all(
        "session_spans",
        filters,
        """
        SELECT session_id, sum(extract(epoch FROM least(ended_at, $2) - greatest(started_at, $1))) AS seconds
        FROM rows WHERE agent = 'claude_code' GROUP BY session_id
        """
      )
      |> Map.new(&{&1.session_id, &1.seconds / 3600})

    ids = MapSet.new(rows, & &1.session_id)
    deliveries = filters |> deliveries() |> Enum.filter(&MapSet.member?(ids, &1.session_id))
    deploy_repos = Deployments.deploy_repos()
    by_session = Enum.group_by(deliveries, & &1.session_id)

    Enum.map(rows, fn r ->
      ds = Map.get(by_session, r.session_id, [])

      %{
        team: r.team,
        person: r.person,
        cost: r.cost * 1.0,
        hours: Map.get(hours, r.session_id, 0.0),
        deliveries: length(ds),
        escapes: Enum.count(ds, &Deployments.escaped?(&1, deploy_repos)),
        skills: Map.get(skills_of, r.session_id, MapSet.new())
      }
    end)
  end

  # Merged pull requests with their first link, and direct pushes, in the
  # window, with the fields of `Deployments.escaped?/2`.
  defp deliveries(filters) do
    prs =
      from(p in PullRequest,
        left_join: dp in "delivery_production",
        on: dp.repo == p.repo and dp.sha == p.merge_commit_sha,
        where:
          not is_nil(p.first_session_id) and p.merged_at >= ^filters.since and
            p.merged_at < ^filters.until,
        select: %{
          session_id: p.first_session_id,
          repo: p.repo,
          reverted_at: p.reverted_at,
          checks: p.merge_checks,
          escape: dp.escape
        }
      )

    direct =
      from(d in DirectDelivery,
        left_join: dp in "delivery_production",
        on: dp.repo == d.repo and dp.sha == d.sha,
        where: d.committed_at >= ^filters.since and d.committed_at < ^filters.until,
        select: %{
          session_id: d.session_id,
          repo: d.repo,
          reverted_at: d.reverted_at,
          checks: d.checks,
          escape: dp.escape
        }
      )

    Repo.all(prs) ++ Repo.all(direct)
  end

  ## Cost

  @doc """
  The cost of each skill row in the window, with its verdict
  (`verdict/2`). `aliases` map a folder name to its skill name, and
  `impact` is the result of `impact/4`. All prices are list prices.

  - Runs: the Skill tool calls and `skill_activated` events of each session
    hour, at least 1 for each hour with either. A Skill tool call also sends
    `skill_activated`, so an hour counts the larger number, a lower bound
    when one hour has both kinds.
  - Size: the skill text enters the context when the skill runs. The size is
    `body_bytes` of the skill in the latest list of the session, else in
    the latest list of the person that has the skill. Without it, the size
    of the Skill tool result counts when it is larger than
    #{@result_text_bytes} bytes, because some agents put the text in the
    result. Claude Code does not: its result is a short line. Else the
    size is unknown, and the run has no load and carry cost.
  - Load: each run with a size, at the cache write price of the model with
    the most requests of the session.
  - Carry: the size times each request of the session from the hour of its
    first run of the skill on, at the cache read price of the model of the
    request. Overhead requests do not count. This differs from the `:skills`
    rule of `Geared.Analytics.Savings`, which takes its size from the Skill
    tool result, so it misses slash commands and the skill text. The rule of
    Savings also needs each request, which the hour rollups do not keep.
    The carry counts every later request, and the whole hour of the first
    run, so it is an upper bound: the agent can compact the context before.
  - Installed overhead: Claude Code puts the description of each installed
    skill in every request. For each session in the window, the description
    tokens of its latest list times its requests that are not overhead
    requests, at the cache read price of each model. It is nil when no
    session with the skill sent `description_bytes`.

  Tokens are bytes divided by #{Context.bytes_per_token()}. `spend` (load
  and carry) is nil when the skill has runs and none of them has a size. `sized` is the
  number of runs with a size, and `tokens` their median tokens. `per_load`
  is the whole cost divided by the runs.
  """
  def cost(filters, aliases, rows, impact) do
    name = fn label ->
      if n = Normalize.skill_name(label), do: Map.get(aliases, n, n)
    end

    runs =
      "session_hour_tools"
      |> Rollups.all(filters, """
      SELECT session_id, person, skill, hour, greatest(calls, size_calls, 1) AS runs,
        result_calls, result_bytes
      FROM rows WHERE tool = 'Skill'
      """)
      |> Enum.map(&%{&1 | skill: name.(&1.skill), hour: utc(&1.hour)})
      |> Enum.group_by(&{&1.session_id, &1.skill})

    ids = runs |> Map.keys() |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    requests = session_requests(filters, ids)

    texts =
      text_bytes(filters, ids, runs |> Map.values() |> List.flatten() |> Enum.map(& &1.person))

    by_skill =
      runs
      |> Enum.map(fn {{id, skill}, hours} ->
        bytes = text_size(texts, id, hd(hours).person, skill, hours)
        reqs = Map.get(requests, id, [])
        n = Enum.sum_by(hours, & &1.runs)
        first = hours |> Enum.map(& &1.hour) |> Enum.min(DateTime)

        model =
          reqs
          |> Enum.group_by(& &1.model, & &1.requests)
          |> Enum.max_by(fn {_model, ks} -> Enum.sum(ks) end, fn -> {nil, []} end)
          |> elem(0)

        later =
          for r <- reqs, DateTime.compare(r.hour, first) != :lt, do: {r.model, r.requests}

        %{
          skill: skill,
          runs: n,
          bytes: bytes,
          usd:
            bytes &&
              price(model, "cache_creation_tokens", n * bytes) +
                Enum.sum_by(later, fn {m, k} -> price(m, "cache_read_tokens", k * bytes) end)
        }
      end)
      |> Enum.group_by(& &1.skill)

    overhead = overhead(filters)
    impact = Map.new(impact, &{&1.skill, &1})

    rows
    |> Enum.map(fn row ->
      groups = Map.get(by_skill, row.name, [])
      sized = Enum.filter(groups, & &1.bytes)
      n = Enum.sum_by(groups, & &1.runs)
      spend = if sized != [] or n == 0, do: Enum.sum_by(sized, & &1.usd) * 1.0
      extra = overhead[row.name]
      total = (spend || 0.0) + (extra || 0.0)

      %{
        skill: row.name,
        loads: n,
        sized: Enum.sum_by(sized, & &1.runs),
        people: row.used,
        tokens: median(for g <- sized, do: div(g.bytes, Context.bytes_per_token())),
        spend: spend,
        overhead: extra,
        per_load: if(n > 0 and spend, do: total / n),
        total: total,
        verdict: verdict(row, impact[row.name])
      }
    end)
    |> Enum.sort_by(&{-&1.total, &1.skill})
  end

  # The size of the skill text of one session: the list of the session, the
  # list of the person, or a Skill tool result that holds the text.
  defp text_size(texts, id, person, skill, hours) do
    sized = Enum.sum_by(hours, & &1.result_calls)
    result = if sized > 0, do: div(Enum.sum_by(hours, & &1.result_bytes), sized), else: 0

    texts[{"session", id, skill}] || texts[{"person", person, skill}] ||
      if(result > @result_text_bytes, do: result)
  end

  # The list price of the tokens in `bytes` as `type`, 0 for a model
  # without a price.
  defp price(model, type, bytes) do
    case Prices.split(model, %{type => bytes / Context.bytes_per_token()}) do
      nil -> 0.0
      parts -> parts |> Map.values() |> Enum.sum()
    end
  end

  # The requests of each session in `ids` that are not overhead requests,
  # for each hour and model.
  defp session_requests(_filters, []), do: %{}

  defp session_requests(filters, ids) do
    "session_hour_models"
    |> Rollups.all(
      filters,
      """
      SELECT session_id, hour, model, sum(requests) AS requests FROM rows
      WHERE thread <> 'overhead' AND session_id = ANY($9) GROUP BY 1, 2, 3
      """,
      [ids]
    )
    |> Enum.group_by(& &1.session_id, &%{&1 | hour: utc(&1.hour)})
  end

  # The `body_bytes` of each skill in the latest list of each session in
  # `ids`, and in the latest list of each person in `people` that has the
  # skill, from the #{@weeks} weeks before the end of the window.
  defp text_bytes(filters, ids, people) do
    Repo.query!(
      """
      WITH k AS MATERIALIZED (
        SELECT session_id, time, list FROM session_skills WHERE time >= $1 AND time < $2
      ), f AS (#{SessionFacts.merged_sql("SELECT session_id FROM k")}),
      keys AS (
        (SELECT DISTINCT ON (session_id) 'session' AS kind, session_id AS key, list, time FROM k
          WHERE session_id = ANY($3) ORDER BY session_id, time DESC)
        UNION ALL
        SELECT 'person', coalesce(f.otel_person, f.person), k.list, max(k.time) FROM k JOIN f USING (session_id)
        WHERE coalesce(f.otel_person, f.person) = ANY($4) GROUP BY 2, 3
      ), l AS (
        SELECT DISTINCT ON (list) list, skills FROM session_skills
        WHERE time >= $1 AND time < $2 AND list IN (SELECT list FROM keys)
      )
      SELECT DISTINCT ON (keys.kind, keys.key, e->>'name') keys.kind, keys.key, e->>'name',
        (e->>'body_bytes')::bigint
      FROM keys JOIN l USING (list) CROSS JOIN LATERAL jsonb_array_elements(l.skills) e
      WHERE e ? 'body_bytes'
      ORDER BY keys.kind, keys.key, e->>'name', keys.time DESC
      """,
      [
        DateTime.add(filters.until, -@weeks * @week),
        filters.until,
        ids,
        people |> Enum.reject(&is_nil/1) |> Enum.uniq()
      ]
    ).rows
    |> Map.new(fn [kind, key, name, bytes] ->
      {{kind, key, name}, bytes}
    end)
  end

  defp median([]), do: nil

  defp median(list) do
    sorted = Enum.sort(list)
    mid = div(length(sorted), 2)

    if rem(length(sorted), 2) == 1,
      do: Enum.at(sorted, mid),
      else: div(Enum.at(sorted, mid - 1) + Enum.at(sorted, mid), 2)
  end

  # The installed overhead of each skill with a description length, in
  # USD. The requests add up for each list and model first, so each list
  # opens once.
  defp overhead(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      , l AS (
        SELECT DISTINCT ON (session_id) session_id, list, skills FROM session_skills
        WHERE session_id IN (SELECT session_id FROM rows) ORDER BY session_id, time DESC
      ), q AS (
        SELECT l.list, r.model, sum(r.requests) AS requests
        FROM rows r JOIN l USING (session_id) WHERE r.thread <> 'overhead' GROUP BY 1, 2
      ), k AS (SELECT DISTINCT ON (list) list, skills FROM l)
      SELECT s->>'name' AS name, q.model, sum(q.requests * (s->>'description_bytes')::bigint) AS bytes
      FROM q JOIN k USING (list) CROSS JOIN LATERAL jsonb_array_elements(k.skills) s
      WHERE s ? 'description_bytes'
      GROUP BY 1, 2
      """
    )
    |> Enum.group_by(& &1.name)
    |> Map.new(fn {name, models} ->
      {name, Enum.sum_by(models, &price(&1.model, "cache_read_tokens", &1.bytes))}
    end)
  end

  @doc """
  The verdict of a skill row from its impact row (`impact/4`, nil when the
  skill has none):

  - `:not_used`: installed, and nobody ran it in the window.
  - `:too_few`: the impact has too few sessions.
  - `:loss`: the band of Leverage, Cost or Slip is fully on the bad side.
  - `:pays_off`: the band of Leverage or Cost is fully on the good side.
  - `:no_gain`: the other skills with enough sessions.
  """
  def verdict(%{sessions: 0}, _impact), do: :not_used

  def verdict(_row, impact) do
    bands = for k <- [:leverage, :cost, :slip], b = impact && impact[k], do: {k, b}
    side = fn {k, b} -> side(k, b) end

    cond do
      bands == [] -> :too_few
      Enum.any?(bands, &(side.(&1) == :bad)) -> :loss
      Enum.any?(bands, fn {k, _} = kb -> k != :slip and side.(kb) == :good end) -> :pays_off
      true -> :no_gain
    end
  end

  # Leverage is better higher. Cost and Slip are better lower.
  defp side(:leverage, %{low: low, high: high}), do: side(-high, -low)
  defp side(_metric, %{low: low, high: high}), do: side(low, high)
  defp side(low, _high) when low > 0, do: :bad
  defp side(_low, high) when high < 0, do: :good
  defp side(_low, _high), do: nil

  ## People

  # One row for each person whom the viewer may see on a person page: the
  # installed skills, and the sessions of each used skill.
  defp person_rows(installed, used, visible) do
    may_see? = fn person -> person && (visible == :all or person in visible) end

    installed =
      installed |> Enum.filter(&(&1.name && may_see?.(&1.person))) |> Enum.group_by(& &1.person)

    used = used |> Enum.filter(&may_see?.(&1.person)) |> Enum.group_by(& &1.person)

    (Map.keys(installed) ++ Map.keys(used))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(fn person ->
      have = installed |> Map.get(person, []) |> Enum.map(& &1.name) |> Enum.uniq() |> Enum.sort()

      runs =
        used
        |> Map.get(person, [])
        |> Enum.group_by(& &1.skill, & &1.session_id)
        |> Enum.map(fn {skill, ids} -> {skill, ids |> Enum.uniq() |> length()} end)
        |> Enum.sort_by(fn {skill, n} -> {-n, skill} end)

      %{
        person: person,
        installed: have,
        used: runs,
        unused: have -- Enum.map(runs, &elem(&1, 0))
      }
    end)
  end
end
