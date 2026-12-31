defmodule Geared.Analytics.Trim do
  @moduledoc """
  Findings that point at something to change ("trim"). Each finding states
  what Geared observed, with the numbers and a link to the rows. It does not
  claim a cause: the kind of task explains much of a difference.

  Rules:

  - A rule needs a minimum sample, so one odd session does not make a
    finding.
  - A rule that needs hook data does not run when hook coverage is below
    80%, because missing commits would make it wrong.

  A finding has `savings` (the rule of `Geared.Analytics.Savings` with a
  `link`) when an estimate applies to it, else nil. The link opens the
  rule on the context page for the same period, team and person.

  The `detail` of a finding has at most two sentences. A longer note is in
  `more`, else nil, and the pages show it behind a detail (rule 10 of
  `docs/archive/vision.md`).

  Every link to data opens the period, the team and the person of the
  filters (`view/4`). For a person, a finding opens a page that filters by
  person: the allow rules open the sessions of the person with those
  approvals. A page that does not filter by person, and has no such page,
  opens without the person: there the reader sees the whole team, where a
  setting applies to everyone.

  ## Ranking

  Each finding has a `kind`, its rule. Geared puts no money value on
  human time, so the kinds are in two lists with their own unit:

  - Time findings carry `minutes` (measured, or nil) and `count`. The hook
    coverage comes first: it is a setup problem, and the other numbers are
    wrong without it. Then the findings with measured minutes, the most
    minutes first. An allow rule has the measured wait of the approvals by
    hand that it would remove (`Geared.Analytics.Permissions.waits/1`).
    Then the findings without measured minutes, by count: an allow rule
    whose prompts have no wait time, and the tool failures. Geared has no
    measured time for a failure (the recovery turn has no own time), so
    the tool failures always rank by count inside this list.
  - Cost findings carry `usd`, the dollars that the finding names, and
    rank by it: the saving estimate of the context, model choice, skill
    and large output rules (`Geared.Analytics.Savings`), the spend of the
    long sessions above their share of the merges, the spend that
    never reached main, and the context cost of the installed skills that
    did not run (`unused_toolset/1`).

  The list starts with the best finding of each kind, taken in turn from
  the two lists: the best time finding, the best cost finding, the next
  time finding of another kind, and so on. When one list has no more
  kinds, the other continues. The other findings follow in the same way.

  `focus/1` is the top of this list with at most one finding of each kind.
  The home page, its "Copy as text" and the digest show it.
  """

  alias Geared.{Analytics, Rollups}
  alias Geared.Analytics.{Delivery, Mcp, Permissions, Plugins, Savings, Skills}
  alias GearedWeb.Format

  @focus 3
  @long_session_hours 4
  @person_pages ["/context", "/tool-failures", "/waste", "/sessions"]

  @doc """
  The findings for the filters. `overview` is `Geared.Analytics.overview/1`
  for the same filters, when the caller has it already. `who` names the
  people of the filters in the text: "people" for a team, "you" or a name
  for one person. `tool_results` is `Geared.Analytics.tool_results/1` for
  the same filters, when the caller has it already.
  """
  def findings(filters, overview \\ nil, who \\ "people", tool_results \\ nil, waste \\ nil) do
    filters
    |> area_queries(overview, who, waste)
    |> Map.merge(%{
      tool_results: fn -> tool_results || Analytics.tool_results(filters) end,
      long_sessions: fn -> long_session_numbers(filters) end,
      unused: fn -> unused_toolset(filters) end
    })
    |> Analytics.concurrently()
    |> ranked(filters)
  end

  @doc "Findings for Permissions, Spend and Context. Each page keeps its own order within one ranking list."
  def area_findings(filters) do
    filters
    |> area_queries(nil, "people")
    |> Analytics.concurrently()
    |> ranked(filters)
  end

  defp area_queries(filters, overview, who, waste \\ nil) do
    %{
      coverage: fn ->
        if overview, do: overview.coverage, else: Delivery.hook_coverage(filters)
      end,
      savings: fn -> Savings.estimates(filters).rules end,
      permissions: fn -> permission_prompts(filters, who) end,
      tokens: fn -> Analytics.tokens(filters) end,
      waste: fn -> waste || Analytics.waste(filters) end
    }
  end

  defp ranked(data, filters) do
    coverage = data.coverage
    hooks_ok? = hooks_ok?(coverage)
    savings = Map.new(data.savings, &{&1.id, saving(&1, filters)})

    [
      hook_coverage: hook_coverage(coverage),
      permission: data.permissions,
      tool_failure: data[:tool_results] && tool_failures(data.tool_results, filters),
      context: context(data.tokens, savings.long, filters),
      long_sessions:
        hooks_ok? && data[:long_sessions] && long_sessions(data.long_sessions, filters),
      waste: hooks_ok? && waste(data.waste, filters),
      model_choice: model_choice(savings.model),
      skills: skills(savings.skills),
      large_outputs: large_outputs(savings.outputs),
      unused_toolset: data[:unused] && data.unused.usd >= 1 && data.unused
    ]
    |> Enum.flat_map(fn {kind, found} ->
      for f <- List.wrap(found), is_map(f), do: Map.put(f, :kind, kind)
    end)
    |> rank()
  end

  @time_kinds [:hook_coverage, :permission, :tool_failure]

  @doc """
  The findings in the order of the moduledoc: the best finding of each
  kind first, taken in turn from the time list and the cost list, then
  the others in the same way. Each finding has its `kind`, and `minutes`
  and `count` for a time kind or `usd` for a cost kind.
  """
  def rank(findings) do
    {time, cost} = Enum.split_with(findings, &(&1.kind in @time_kinds))

    time =
      Enum.sort_by(time, fn f ->
        {f.kind != :hook_coverage, f.minutes == nil, -(f.minutes || 0), -f.count}
      end)

    cost = Enum.sort_by(cost, &(-&1.usd))
    {best_time, best_cost} = {Enum.uniq_by(time, & &1.kind), Enum.uniq_by(cost, & &1.kind)}

    alternate(best_time, best_cost) ++ alternate(time -- best_time, cost -- best_cost)
  end

  defp alternate([a | as], [b | bs]), do: [a, b | alternate(as, bs)]
  defp alternate(as, bs), do: as ++ bs

  @doc """
  The top #{@focus} of the ranked `findings` of `findings/4`, with at most
  one finding of each kind. With fewer kinds, it has fewer findings.
  """
  def focus(findings), do: findings |> Enum.uniq_by(& &1.kind) |> Enum.take(@focus)

  @doc """
  The findings of the delivery page, from the same rules as `findings/4`:
  hook coverage and long sessions. `overview` is `Geared.Analytics.overview/1`
  for the same filters.
  """
  def delivery_findings(filters, overview) do
    [
      hook_coverage(overview.coverage),
      hooks_ok?(overview.coverage) && long_sessions(long_session_numbers(filters), filters)
    ]
    |> Enum.filter(&is_map/1)
  end

  @doc """
  Whether the hook coverage (`Geared.Analytics.Delivery.hook_coverage/1`)
  is high enough for the rules that need hook data: at least 80% of the
  Claude Code sessions with a commit sent it through the hook, or no such
  session. The delivery page warns below it.
  """
  def hooks_ok?(coverage),
    do: coverage.otel_sessions == 0 or coverage.with_hook / coverage.otel_sessions >= 0.8

  defp upcase_first(text) do
    {first, rest} = String.split_at(text, 1)
    String.upcase(first) <> rest
  end

  defp finding(id, title, detail, link, savings \\ nil, more \\ nil),
    do: %{id: id, title: title, detail: detail, link: link, savings: savings, more: more}

  defp time(finding, minutes, count), do: Map.merge(finding, %{minutes: minutes, count: count})
  defp cost(finding, usd), do: Map.put(finding, :usd, usd)

  # The link to a page of data for the period, team and person of the
  # filters. The person goes only to a page that filters by person. For a
  # person, `opts[:person]` can name such a page with its dimensions, for
  # the rows of the person.
  defp view(path, filters, dims \\ [], opts \\ []) do
    days = round(DateTime.diff(filters.until, filters.since) / 86_400)

    {path, dims} =
      if filters[:person] && path not in @person_pages,
        do: Keyword.get(opts, :person, {path, dims}),
        else: {path, dims}

    query =
      [
        range: if(days in [7, 14, 30], do: "#{days}d", else: "all"),
        team: filters[:chosen_teams] && Enum.join(filters.chosen_teams, ","),
        person: if(path in @person_pages, do: filters[:person])
      ]
      |> Kernel.++(dims)
      |> Enum.reject(fn {_, v} -> is_nil(v) end)

    "#{path}?#{URI.encode_query(query)}"
  end

  # The estimate of a rule with its link, or nil when it is zero.
  defp saving(%{usd: usd} = rule, filters) when usd > 0,
    do: Map.put(rule, :link, view("/context", filters) <> "#savings-#{rule.id}")

  defp saving(_rule, _filters), do: nil

  # A savings rule without an observational finding of its own needs at
  # least 5 sessions and $1, so one odd session does not make a finding.
  defp enough?(rule), do: rule != nil and rule.sessions >= 5 and rule.usd >= 1

  defp top_label(%{labels: [{label, _} | _]}), do: label
  defp top_label(_rule), do: "unknown"

  defp model_choice(rule) do
    if enough?(rule) do
      finding(
        "savings-model",
        "Small work on expensive models",
        "#{rule.sessions} small sessions ran on a model with a cheaper alternative. Most of the saving is from #{top_label(rule)}.",
        rule.link,
        rule,
        "The cheaper model can need more turns, so the saving is an upper bound."
      )
      |> cost(rule.usd)
    end
  end

  defp skills(rule) do
    if enough?(rule) do
      finding(
        "savings-skills",
        "Loaded skills stay in the context",
        "#{rule.sessions} sessions carried a loaded skill, mostly #{top_label(rule)}, through their later requests. Geared cannot tell if the sessions used the skill.",
        rule.link,
        rule
      )
      |> cost(rule.usd)
    end
  end

  defp large_outputs(rule) do
    if enough?(rule) do
      finding(
        "savings-outputs",
        "Large tool outputs stay in the context",
        "#{rule.sessions} sessions carried large tool outputs, mostly from #{top_label(rule)}. A subagent can read a large output and return a short answer.",
        rule.link,
        rule
      )
      |> cost(rule.usd)
    end
  end

  defp hook_coverage(%{otel_sessions: n, with_hook: h}) when n > 0 and h < n do
    finding(
      "hook-coverage",
      "Install the hook on every machine",
      "#{n - h} of #{n} Claude Code sessions made a commit but sent no hook call. Their commits and pull requests are missing from delivery numbers.",
      "/setup"
    )
    |> time(nil, n - h)
  end

  defp hook_coverage(_coverage), do: nil

  # Prompts that a person approved by hand at least 5 times, with an allow
  # rule that would remove them. The rules with the most measured wait
  # come first, then the rules without a measured wait, by count.
  defp permission_prompts(filters, who) do
    filters
    |> Permissions.permissions()
    |> Enum.filter(&(&1.by_user >= 5))
    |> Enum.map(&{&1, Permissions.suggestion(&1)})
    |> Enum.filter(fn {_row, rule} -> rule end)
    |> Enum.sort_by(fn {row, _rule} ->
      {row.approvals_waited == 0, -row.approval_wait_seconds, -row.by_user}
    end)
    |> Enum.take(3)
    |> Enum.map(fn {row, rule} ->
      minutes = if row.approvals_waited > 0, do: row.approval_wait_seconds / 60

      finding(
        "permission-#{rule}",
        "Allow #{rule}",
        "#{upcase_first(who)} approved #{approval(row)} by hand #{row.by_user} times. #{wait_text(row)}",
        view("/permissions", filters, [], person: {"/sessions", [approval: approval(row)]})
      )
      |> time(minutes, row.by_user)
    end)
  end

  # The approval of a row as the drill of the sessions list names it:
  # "Bash git status".
  defp approval(row), do: "#{row.tool}#{if row.command, do: " #{row.command}"}"

  defp wait_text(%{approvals_waited: 0}),
    do: "Geared has no wait time for these prompts, so this rule ranks by count."

  defp wait_text(%{approvals_waited: n, by_user: n} = row),
    do: "The agent waited #{Format.duration(row.approval_wait_seconds)} for these answers."

  defp wait_text(row),
    do:
      "The agent waited #{Format.duration(row.approval_wait_seconds)} for the #{row.approvals_waited} of these answers with a wait time."

  @doc """
  The findings of the tools with at least 20 calls that fail 10% of the
  time or more, from `Geared.Analytics.tool_results/1`. The toolset page
  shows them too.
  """
  def tool_failures(tool_results, filters) do
    tool_results
    |> Enum.filter(&(&1.calls >= 20 and &1.failures / &1.calls >= 0.1))
    |> Enum.take(3)
    |> Enum.map(fn t ->
      finding(
        "tool-#{t.tool}",
        "#{t.tool || "A tool"} fails #{round(t.failures / t.calls * 100)}% of the time",
        "#{t.failures} of #{t.calls} calls failed. Each failure costs a model turn to recover.",
        view("/tool-failures", filters, tool: t.tool)
      )
      |> time(nil, t.failures)
    end)
  end

  # Cache reads are context that the model reads again on every turn.
  defp context(tokens, savings, filters) do
    total = tokens |> Map.values() |> Enum.sum()
    read = tokens["cache_read_tokens"] || 0

    if total > 1_000_000 and read / total >= 0.9 do
      finding(
        "context",
        "Most tokens are repeated context",
        "#{round(read / total * 100)}% of the tokens were cache reads: the conversation so far and the fixed context, which long sessions read again on each turn. Shorter sessions and handoffs keep it small.",
        view("/context", filters),
        savings
      )
      |> cost(if(savings, do: savings.usd, else: 0))
    end
  end

  # Spend and merged pull requests of sessions longer than the limit,
  # compared with all sessions. At least 5 long sessions.
  defp long_sessions(s, filters) do
    if s.long >= 5 and s.spend > 0 and s.delivered > 0 do
      long_spend = s.long_spend / s.spend
      long_delivered = s.long_delivered / s.delivered

      if long_spend - long_delivered >= 0.2 do
        finding(
          "long-sessions",
          "Sessions over #{@long_session_hours} h: #{round(long_spend * 100)}% of token cost, #{round(long_delivered * 100)}% of the merges",
          "#{s.long} sessions longer than #{@long_session_hours} h took #{round(long_spend * 100)}% of token cost and are in #{round(long_delivered * 100)}% of the merged pull requests.",
          view("/sessions", filters, sort: "duration"),
          nil,
          "Long sessions read more context again on each turn. Compare their tasks before you change how people work."
        )
        |> cost((long_spend - long_delivered) * s.spend)
      end
    end
  end

  @doc """
  The numbers of the long sessions finding: the sessions with spend in the
  filters, the `long` ones (over #{@long_session_hours} h), their `spend`
  and `long_spend`, and the sessions with a merged pull request
  (`delivered` and `long_delivered`).
  """
  def long_session_numbers(filters) do
    [s] =
      Rollups.all(
        "session_hours",
        filters,
        """
        , s AS (
          SELECT session_id, extract(epoch FROM max(last) - min(first)) / 3600 > $9 AS long,
            sum(cost) AS cost
          FROM rows WHERE events > 0 GROUP BY session_id HAVING sum(cost) IS NOT NULL
        ), m AS (
          SELECT DISTINCT e.session_id FROM events e
          JOIN pull_requests p ON p.url = e.data->>'url'
          WHERE e.kind = 'pull_request' AND p.state = 'merged' AND e.session_id IN (SELECT session_id FROM s)
        )
        SELECT count(*) FILTER (WHERE long) AS long, coalesce(sum(cost), 0) AS spend,
          coalesce(sum(cost) FILTER (WHERE long), 0) AS long_spend,
          count(m.session_id) AS delivered, count(m.session_id) FILTER (WHERE long) AS long_delivered
        FROM s LEFT JOIN m ON m.session_id = s.session_id
        """,
        [@long_session_hours]
      )

    s
  end

  @doc """
  The finding of the installed skills, MCP servers and plugins that did not
  run in the window, or nil when there are none. The toolset page shows it
  too.

  - Skills: the skills that people installed and nobody ran
    (`Geared.Analytics.Skills.list/1`). Their cost is the installed overhead
    (`Geared.Analytics.Skills.overhead/1`): the description of each skill in
    every request. A skill without a description length has no cost, and
    the finding says when no skill has one.
  - MCP servers: the installed servers that no person used
    (`Geared.Analytics.Mcp.unused/1`). Their cost is the context cost
    (`Geared.Analytics.Mcp.context/1`): the size of their tools in every
    request. A server without context sizes has no cost, and the finding
    says when no server has one.
  - Plugins: the installed plugins that no person used, when Geared can see
    a use (`Geared.Analytics.Plugins.unused?/1`). A plugin has no cost of
    its own: its skills and MCP servers are in the lists above.

  `usd` is the cost of the skills and the servers, 0 when it is not known.
  `loaded` takes the parts that a page has already: `skills` (the skill
  rows of `Geared.Analytics.Skills.list/1`), `overhead`
  (`Skills.overhead/1`), `servers` (`Geared.Analytics.Mcp.unused/1`),
  `server_costs` (the `cost` of `Mcp.context/1`) and `plugins` (the rows
  of `Plugins.page/1`). `kinds` limits the finding to some of "skill",
  "mcp" and "plugin": each toolset tab names only its own kind. The
  toolset page always shows the finding. `findings/4` (Home and the digest) keeps it only at
  $1 or more, the floor of the other cost findings.
  """
  def unused_toolset(filters, loaded \\ %{}, kinds \\ ~w(skill mcp plugin)) do
    on? = &(&1 in kinds)

    %{
      skills: rows,
      overhead: overhead,
      servers: servers,
      server_costs: server_costs,
      plugins: plugin_rows
    } =
      Analytics.concurrently(%{
        skills: fn ->
          if on?.("skill"), do: loaded[:skills] || Skills.list(filters).skills, else: []
        end,
        overhead: fn ->
          if on?.("skill"), do: loaded[:overhead] || Skills.overhead(filters), else: %{}
        end,
        servers: fn -> if on?.("mcp"), do: loaded[:servers] || Mcp.unused(filters), else: [] end,
        server_costs: fn ->
          if on?.("mcp"), do: loaded[:server_costs] || Mcp.context(filters).cost, else: %{}
        end,
        plugins: fn ->
          if on?.("plugin"), do: loaded[:plugins] || Plugins.page(filters).rows, else: []
        end
      })

    skills = for s <- rows, s.installed > 0 and s.used == 0, do: s.name
    plugins = for p <- plugin_rows, Plugins.unused?(p), do: p.name
    skill_usd = sum_known(for name <- skills, do: overhead[name])
    server_usd = sum_known(for name <- servers, do: server_costs[name])

    unused =
      Enum.reject(
        [
          {"skill", skills, "skill"},
          {"mcp", servers, "MCP server"},
          {"plugin", plugins, "plugin"}
        ],
        &(elem(&1, 1) == [])
      )

    if unused != [] do
      names = unused_names(unused)
      [{kind, _, _} | _] = unused

      finding(
        "unused-toolset",
        "Installed, but not used: #{names}",
        Enum.join(
          ["#{upcase_first(names)} ran 0 times."] ++
            unused_cost(skills, skill_usd, "skills", "description length") ++
            unused_cost(servers, server_usd, "MCP servers", "context size"),
          " "
        ),
        view("/toolset", filters, kind: kind)
      )
      |> cost((skill_usd || 0.0) + (server_usd || 0.0))
    end
  end

  # The sum of the known costs, nil when none is known.
  defp sum_known(costs) do
    case Enum.reject(costs, &is_nil/1) do
      [] -> nil
      known -> Enum.sum(known)
    end
  end

  # "1 installed skill", "2 installed skills and 1 MCP server", "1
  # installed skill, 1 MCP server and 2 plugins".
  defp unused_names([{_, first, noun} | rest]) do
    parts =
      [count(length(first), "installed " <> noun)] ++
        for {_, names, noun} <- rest, do: count(length(names), noun)

    case Enum.split(parts, -1) do
      {[], [one]} -> one
      {head, [last]} -> Enum.join(head, ", ") <> " and " <> last
    end
  end

  defp count(1, noun), do: "1 #{noun}"
  defp count(n, noun), do: "#{n} #{noun}s"

  defp unused_cost([], _usd, _noun, _size), do: []

  defp unused_cost(_names, nil, noun, size),
    do: ["The client sent no #{size}, so the cost of the #{noun} is not known."]

  defp unused_cost(_names, usd, noun, _size),
    do: ["The #{noun} cost #{Format.usd(usd)} in context."]

  # At least 40% of token cost came from work that did not reach main (`Analytics.waste/1`).
  # The link opens the sessions of all of it.
  defp waste(%{share: share} = w, filters) do
    if share != nil and share >= 0.4 and w.total >= 10 do
      finding(
        "spend-never-reached-main",
        "#{round(share * 100)}% of token cost came from work that did not reach main",
        "Code sessions with no commit and closed pull requests took #{Format.usd(w.waste)} of #{Format.usd(w.total)}.",
        view("/waste", filters)
      )
      |> cost(w.waste)
    end
  end
end
