defmodule Geared.Analytics.Skills do
  @moduledoc """
  The skills of Claude Code: which skills people have installed, which
  skills they use and what each skill costs.

  - Installed: the Geared client sends the names and scopes of the skills
    in `.claude/skills` and `~/.claude/skills`, and of the skills of the
    enabled plugins (scope `plugin`, named `plugin:skill` as Claude Code
    reports their runs), at each session start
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
  - Window rows come from the rollups to the hour. The last run reads the
    last #{13} weeks before the end of the window. A week is 7 days back
    from the end of the window.

  The practices page compares the sessions that ran each skill with the
  other sessions (`by_root/1`, `Geared.Analytics.SessionDrivers`).
  """

  import Ecto.Query
  alias Geared.{Repo, Rollups}
  alias Geared.Activity.Prices
  alias Geared.Analytics.{Context, Query, SessionScope}
  alias Geared.Ingest.Normalize
  alias Geared.Outcomes.PullRequest

  @weeks 13
  @week 7 * 86_400
  @listed_description 1536
  @result_text_bytes 1_000

  def weeks, do: @weeks

  @doc """
  Everything that the toolset page shows about skills for the filters,
  as `aggregates`: the skill rows, the `unnamed` runs and the `cost` of
  each skill. The people who send a skill list come from
  `Geared.Analytics.Health.coverage/2`.
  """
  def page(filters) do
    %{aliases: aliases, unnamed: unnamed} = runs = runs(filters)
    %{skills: rows} = window(runs, filters)

    aggregates = %{
      skills: rows,
      unnamed:
        unnamed
        |> Enum.filter(&in_window?(&1.last, filters))
        |> Enum.map(& &1.session_id)
        |> Enum.uniq()
        |> length(),
      cost: cost(filters, aliases, rows)
    }

    %{aggregates: aggregates}
  end

  @doc """
  The skill rows of `page/1` and the people who sent a list
  (`reporting`), without the cost: for the person page, with a person
  filter.
  """
  def list(filters), do: filters |> runs() |> window(filters)

  defp window(%{installed: installed, used: used}, filters) do
    window_installed = Enum.filter(installed, &in_window?(&1.last, filters))
    window_used = Enum.filter(used, &in_window?(&1.last, filters))

    %{
      skills: skill_rows(window_installed, window_used, used),
      reporting: window_installed |> Enum.map(& &1.person) |> people() |> length()
    }
  end

  @doc """
  The sessions of the window that used `skill`: the `sessions` of its row
  in `page/1`.
  """
  def session_ids(filters, skill) do
    %{used: used} = runs(filters)
    for r <- used, r.skill == skill, in_window?(r.last, filters), uniq: true, do: r.session_id
  end

  @doc """
  The people of the window who installed `skill` and who ran it, as
  `%{installed: names, ran: names}` in name order: the people that the
  `installed` and `used` counts of its row in `page/1` count.
  """
  def people(filters, skill) do
    %{installed: installed, used: used} = runs(filters)

    names = fn rows ->
      for(r <- rows, in_window?(r.last, filters), do: r.person) |> people() |> Enum.sort()
    end

    %{
      installed: names.(Enum.filter(installed, &(&1.name == skill))),
      ran: names.(Enum.filter(used, &(&1.skill == skill)))
    }
  end

  @doc """
  The skills that each main session (`root`) ran in the window, as a map
  from the root to a set of names, with the runs of `page/1`.
  """
  def by_root(filters) do
    %{used: used} = runs(filters)

    for r <- used, in_window?(r.last, filters), reduce: %{} do
      acc -> Map.update(acc, r.root, MapSet.new([r.skill]), &MapSet.put(&1, r.skill))
    end
  end

  # The installed skills and the named and unnamed runs of the last weeks
  # before the end of the window.
  defp runs(filters) do
    long = long(filters)
    installed = installed(long)
    aliases = aliases(installed)
    listed = for i <- installed, i.name, into: MapSet.new(), do: i.name

    {used, unnamed} =
      long
      |> used()
      |> Enum.map(&canonical(&1, aliases))
      |> Enum.filter(&(&1.via == "tool" or MapSet.member?(listed, &1.skill)))
      |> split_unnamed()

    %{installed: installed, aliases: aliases, used: used, unnamed: unnamed}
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
    [keys, names] = Query.team_name_params(filters)

    groups =
      from [c, f] in SessionScope.join_facts(skill_lists(filters), filters),
        left_join:
          n in fragment(
            "SELECT * FROM unnest(?::text[], ?::text[]) AS t(key, name)",
            ^keys,
            ^names
          ),
        on: n.key == fragment("lower(?)", coalesce(f.otel_team, f.team)),
        where: f.agent == "claude_code",
        group_by: [
          coalesce(n.name, coalesce(f.otel_team, f.team)),
          coalesce(f.otel_person, f.person),
          c.list
        ],
        select: %{
          team: coalesce(n.name, coalesce(f.otel_team, f.team)),
          person: coalesce(f.otel_person, f.person),
          list: c.list,
          first: min(c.time),
          last: max(c.time)
        }

    from(g in "skill_groups",
      join: l in subquery(list_contents(filters, "skill_groups")),
      on: l.list == g.list,
      left_lateral_join: s in fragment("jsonb_array_elements(?)", l.skills),
      on: true,
      group_by: [g.team, g.person, selected_as(:name), selected_as(:scope), selected_as(:folder)],
      select: %{
        team: g.team,
        person: g.person,
        name: selected_as(fragment("?->>'name'", s.value), :name),
        scope: selected_as(fragment("?->>'scope'", s.value), :scope),
        folder: selected_as(fragment("?->>'folder'", s.value), :folder),
        first: type(min(g.first), :utc_datetime_usec),
        last: type(max(g.last), :utc_datetime_usec)
      }
    )
    |> with_cte("skill_groups", as: ^groups)
    |> Repo.all()
  end

  defp skill_lists(filters) do
    from l in "session_skills",
      where: l.time >= ^filters.since and l.time < ^filters.until,
      select: %{session_id: l.session_id, time: l.time, list: l.list}
  end

  defp list_contents(filters, source) do
    lists = from k in source, select: k.list

    from l in "session_skills",
      where: l.time >= ^filters.since and l.time < ^filters.until,
      where: l.list in subquery(lists),
      distinct: l.list,
      select: %{list: l.list, skills: l.skills}
  end

  defp long(filters), do: %{filters | since: DateTime.add(filters.until, -@weeks * @week)}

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
  The runs of skills in the filters: one row for each session (with its
  main session, `root`), skill and week back from the end of the window (`ago`, 0 for the last 7 days), with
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
        SELECT session_id, root, team, person, skill, #{String.replace(ago, "%s", "hour")} AS ago,
          min(hour) AS first, max(hour) AS last, 'tool' AS via
        FROM rows WHERE tool = 'Skill'
        GROUP BY 1, 2, 3, 4, 5, 6
        """
      )

    commands =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT session_id, root, team, person, command_name AS skill,
          #{String.replace(ago, "%s", "started_at")} AS ago,
          min(started_at) AS first, max(started_at) AS last, 'command' AS via
        FROM rows WHERE command_source = 'custom' AND started_at >= $1 AND started_at < $2
        GROUP BY 1, 2, 3, 4, 5, 6
        """
      )

    Enum.map(tools ++ commands, fn r ->
      %{r | skill: Normalize.skill_name(r.skill), first: utc(r.first), last: utc(r.last)}
    end)
  end

  defp canonical(row, aliases), do: %{row | skill: Map.get(aliases, row.skill, row.skill)}

  defp split_unnamed(rows), do: Enum.split_with(rows, & &1.skill)

  ## Skill rows

  # The window rows of each skill. The last run comes from the runs of
  # the last weeks (`long_used`).
  defp skill_rows(installed, used, long_used) do
    installers = installed |> Enum.filter(& &1.name) |> Enum.group_by(& &1.name)
    users = Enum.group_by(used, & &1.skill)
    long_users = Enum.group_by(long_used, & &1.skill)

    (Map.keys(installers) ++ Map.keys(users))
    |> Enum.uniq()
    |> Enum.map(fn name ->
      ins = Map.get(installers, name, [])
      use = Map.get(users, name, [])

      %{
        name: name,
        scopes: ins |> Enum.map(& &1.scope) |> Enum.uniq() |> Enum.sort(),
        installed: ins |> Enum.map(& &1.person) |> people() |> length(),
        used: use |> Enum.map(& &1.person) |> people() |> length(),
        sessions: use |> Enum.map(& &1.session_id) |> Enum.uniq() |> length(),
        last_used:
          long_users
          |> Map.get(name, [])
          |> Enum.map(& &1.last)
          |> Enum.max(DateTime, fn -> nil end)
      }
    end)
    |> Enum.sort_by(&{-&1.used, -&1.installed, &1.name})
  end

  ## Deliveries

  @doc """
  The deliveries of the window with their session: merged pull requests
  with their first link.
  """
  def deliveries(filters) do
    from(p in PullRequest,
      where:
        not is_nil(p.first_session_id) and p.merged_at >= ^filters.since and
          p.merged_at < ^filters.until,
      select: %{session_id: p.first_session_id}
    )
    |> Repo.all()
  end

  ## Cost

  @doc """
  The cost of each skill row in the window. `aliases` map a folder name
  to its skill name. All prices are list prices.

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
    request. Overhead requests do not count. The `:skills` rule of
    `Geared.Analytics.Savings` counts only Skill tool calls, takes the size
    from the list of the session only, and needs each request, which the
    hour rollups do not keep.
    The carry counts every later request, and the whole hour of the first
    run, so it is an upper bound: the agent can compact the context before.
  - Installed overhead: the agent puts a line for each installed skill in
    every request. For each session in the window, the size of the line
    times the requests of the session that are not overhead requests, at
    the cache read price of each model. The size is `listed_bytes` of the
    skill in the context sizes of the session (`session_contexts`), the
    exact line. A session without context sizes, or whose context sizes
    list no skill, uses `description_bytes` of its latest list instead.
    Claude Code cuts a description at #{@listed_description} characters, so
    the description of a Claude Code session counts at most
    #{@listed_description} bytes. Codex cuts at other sizes, so its
    description counts whole. It is nil when no session with the skill
    sent a size.

  The token estimate uses `Geared.Analytics.Context.bytes_per_token/0`. `spend` (load
  and carry) is nil when the skill has runs and none of them has a size. `sized` is the
  number of runs with a size, and `tokens` their median tokens. `per_load`
  is the whole cost divided by the runs.
  """
  def cost(filters, aliases, rows) do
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

    overhead = overhead(filters, aliases)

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
        total: total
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
      result_text_bytes(result)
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
    filters = long(filters)
    people = people(people)

    by_person =
      from k in "skill_lists",
        join: f in subquery(SessionScope.merged_facts("skill_lists")),
        on: f.session_id == k.session_id,
        where: coalesce(f.otel_person, f.person) in ^people,
        group_by: [coalesce(f.otel_person, f.person), k.list],
        select: %{
          kind: "person",
          key: coalesce(f.otel_person, f.person),
          list: k.list,
          time: max(k.time)
        }

    latest =
      from k in "skill_lists",
        where: k.session_id in ^ids,
        distinct: k.session_id,
        order_by: [desc: k.time],
        select: %{kind: "session", key: k.session_id, list: k.list, time: k.time}

    keys = from k in subquery(latest), select: k, union_all: ^by_person

    from(k in "skill_keys",
      join: l in subquery(list_contents(filters, "skill_keys")),
      on: l.list == k.list,
      cross_lateral_join: e in fragment("jsonb_array_elements(?)", l.skills),
      where: fragment("? \\? 'body_bytes'", e.value),
      distinct: [k.kind, k.key, fragment("?->>'name'", e.value)],
      order_by: [desc: k.time],
      select:
        {{k.kind, k.key, fragment("?->>'name'", e.value)},
         fragment("(?->>'body_bytes')::bigint", e.value)}
    )
    |> with_cte("skill_lists", as: ^skill_lists(filters), materialized: true)
    |> with_cte("skill_keys", as: ^keys)
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The `body_bytes` of each skill in the latest list of each session in
  `ids`, by `{session_id, name}`. The `:skills` rule of
  `Geared.Analytics.Savings` and the skill loads of
  `Geared.Analytics.Context` take the size of a skill text from here.
  """
  def session_text_bytes([]), do: %{}

  def session_text_bytes(ids) do
    latest =
      from l in "session_skills",
        where: l.session_id in ^Enum.uniq(ids),
        distinct: l.session_id,
        order_by: [desc: l.time],
        select: %{session_id: l.session_id, skills: l.skills}

    from(l in subquery(latest),
      cross_lateral_join: e in fragment("jsonb_array_elements(?)", l.skills),
      where: fragment("? \\? 'body_bytes'", e.value),
      distinct: [l.session_id, fragment("?->>'name'", e.value)],
      select:
        {{l.session_id, fragment("?->>'name'", e.value)},
         fragment("(?->>'body_bytes')::bigint", e.value)}
    )
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  The size of a skill text from the size of a Skill tool result: the
  result when it is larger than #{@result_text_bytes} bytes, because some
  agents put the text in the result, else nil. Claude Code puts a short
  line in the result.
  """
  def result_text_bytes(bytes) when is_integer(bytes) and bytes > @result_text_bytes, do: bytes
  def result_text_bytes(_bytes), do: nil

  defp median([]), do: nil

  defp median(list) do
    sorted = Enum.sort(list)
    mid = div(length(sorted), 2)

    if rem(length(sorted), 2) == 1,
      do: Enum.at(sorted, mid),
      else: div(Enum.at(sorted, mid - 1) + Enum.at(sorted, mid), 2)
  end

  @doc """
  The installed overhead of each skill with a size, in USD, as in
  `cost/3`. The query reads only the sessions with a skill list or context
  sizes. The requests add up for each list, or each list of context sizes,
  and model first, so each list opens once. The agent can list a skill
  under its folder name, so `aliases` map each name to the skill name of
  the lists, as for runs. `overhead/1` reads the aliases of the installed
  skills of the last weeks, as `page/1`.
  """
  def overhead(filters), do: overhead(filters, aliases(installed(long(filters))))

  def overhead(filters, aliases) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      , r AS (
        SELECT session_id, agent, model, sum(requests) AS requests FROM rows
        WHERE thread <> 'overhead'
          AND session_id IN (SELECT session_id FROM session_contexts UNION ALL SELECT session_id FROM session_skills)
        GROUP BY 1, 2, 3
      ), x AS (
        SELECT session_id, skills FROM session_contexts
        WHERE session_id IN (SELECT session_id FROM r) AND jsonb_array_length(skills) > 0
      ), l AS (
        SELECT DISTINCT ON (session_id) session_id, list, skills FROM session_skills
        WHERE session_id IN (SELECT session_id FROM r) AND session_id NOT IN (SELECT session_id FROM x)
        ORDER BY session_id, time DESC
      ), q AS (
        SELECT l.list, r.model, r.agent = 'claude_code' AS cut, sum(r.requests) AS requests
        FROM r JOIN l USING (session_id) GROUP BY 1, 2, 3
      ), k AS (SELECT DISTINCT ON (list) list, skills FROM l),
      y AS (
        SELECT x.skills, r.model, sum(r.requests) AS requests FROM r JOIN x USING (session_id) GROUP BY 1, 2
      )
      SELECT s->>'name' AS name, q.model,
        sum(q.requests * least((s->>'description_bytes')::bigint, CASE WHEN q.cut THEN $9::bigint END)) AS bytes
      FROM q JOIN k USING (list) CROSS JOIN LATERAL jsonb_array_elements(k.skills) s
      WHERE s ? 'description_bytes'
      GROUP BY 1, 2
      UNION ALL
      SELECT s->>'name', y.model, sum(y.requests * (s->>'listed_bytes')::bigint)
      FROM y CROSS JOIN LATERAL jsonb_array_elements(y.skills) s
      GROUP BY 1, 2
      """,
      [@listed_description]
    )
    |> Enum.group_by(&Map.get(aliases, &1.name, &1.name))
    |> Map.new(fn {name, models} ->
      {name, Enum.sum_by(models, &price(&1.model, "cache_read_tokens", &1.bytes))}
    end)
  end
end
