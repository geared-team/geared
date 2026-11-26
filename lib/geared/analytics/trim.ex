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
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Analytics, Repo}
  alias Geared.Activity.Event
  alias Geared.Analytics.{Permissions, Savings}

  @long_session_hours 4

  @doc """
  The findings for the filters. `overview` is `Geared.Analytics.overview/1`
  for the same filters, when the caller has it already.
  """
  def findings(filters, overview \\ nil) do
    overview = overview || Analytics.overview(filters)
    coverage = overview.coverage
    hooks_ok? = coverage.otel_sessions == 0 or coverage.with_hook / coverage.otel_sessions >= 0.8
    savings = Map.new(Savings.estimates(filters).rules, &{&1.id, saving(&1, filters)})

    [
      hook_coverage(coverage),
      permission_prompts(filters),
      tool_failures(Analytics.tool_results(filters)),
      context(Analytics.tokens(filters), savings.long),
      hooks_ok? && long_sessions(filters),
      hooks_ok? && spend_without_commit(overview.total),
      model_choice(savings.model),
      skills(savings.skills),
      large_outputs(savings.outputs)
    ]
    |> List.flatten()
    |> Enum.filter(&is_map/1)
  end

  defp finding(id, title, detail, link, savings \\ nil),
    do: %{id: id, title: title, detail: detail, link: link, savings: savings}

  # The estimate of a rule with its link, or nil when it is zero.
  defp saving(%{usd: usd} = rule, filters) when usd > 0 do
    days = round(DateTime.diff(filters.until, filters.since) / 86_400)

    query =
      [
        range: if(days in [7, 14, 30], do: "#{days}d", else: "all"),
        team: if(match?([_], filters.teams), do: hd(filters.teams)),
        person: filters[:person]
      ]
      |> Enum.reject(fn {_, v} -> is_nil(v) end)

    Map.put(rule, :link, "/context?#{URI.encode_query(query)}#savings-#{rule.id}")
  end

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
        "#{rule.sessions} small sessions ran on a model with a cheaper alternative. Most of the saving is from #{top_label(rule)}. The cheaper model can need more turns, so the saving is an upper bound.",
        rule.link,
        rule
      )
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
    end
  end

  defp hook_coverage(%{otel_sessions: n, with_hook: h}) when n > 0 and h < n do
    finding(
      "hook-coverage",
      "Install the hook on every machine",
      "#{n - h} of #{n} Claude Code sessions made a commit but sent no hook call. Their commits and pull requests are missing from delivery numbers.",
      "/setup"
    )
  end

  defp hook_coverage(_coverage), do: nil

  # Prompts that a person approved by hand at least 5 times, with an allow
  # rule that would remove them.
  defp permission_prompts(filters) do
    filters
    |> Permissions.permissions()
    |> Enum.filter(&(&1.by_user >= 5))
    |> Enum.map(&{&1, Permissions.suggestion(&1)})
    |> Enum.filter(fn {_row, rule} -> rule end)
    |> Enum.take(3)
    |> Enum.map(fn {row, rule} ->
      finding(
        "permission-#{rule}",
        "Allow #{rule}",
        "People approved #{row.tool}#{if row.command, do: " #{row.command}"} by hand #{row.by_user} times. Each prompt stops the agent until someone answers.",
        "/permissions"
      )
    end)
  end

  # Tools with at least 20 calls that fail 10% of the time or more.
  defp tool_failures(tool_results) do
    tool_results
    |> Enum.filter(&(&1.calls >= 20 and &1.failures / &1.calls >= 0.1))
    |> Enum.take(3)
    |> Enum.map(fn t ->
      finding(
        "tool-#{t.tool}",
        "#{t.tool || "A tool"} fails #{round(t.failures / t.calls * 100)}% of the time",
        "#{t.failures} of #{t.calls} calls failed. Each failure costs a model turn to recover.",
        "/usage"
      )
    end)
  end

  # Cache reads are context that the model reads again on every turn.
  defp context(tokens, savings) do
    total = tokens |> Map.values() |> Enum.sum()
    read = tokens["cache_read_tokens"] || 0

    if total > 1_000_000 and read / total >= 0.9 do
      finding(
        "context",
        "Most tokens are context read again",
        "#{round(read / total * 100)}% of the tokens were cache reads: context that long sessions read again on each turn. Shorter sessions and handoffs keep it small.",
        "/usage",
        savings
      )
    end
  end

  # Spend and merged pull requests of sessions longer than the limit,
  # compared with all sessions. At least 5 long sessions.
  defp long_sessions(filters) do
    sessions =
      from(e in Event,
        where: not is_nil(e.session_id) and not is_nil(e.kind),
        group_by: e.session_id,
        select: %{
          id: e.session_id,
          hours: fragment("extract(epoch from max(?) - min(?)) / 3600", e.time, e.time),
          cost: filter(sum(cost_sql(e.data)), e.kind == "request")
        }
      )
      |> scope(filters)
      |> Repo.all()
      |> Enum.filter(& &1.cost)

    merged = merged_sessions()
    long = Enum.filter(sessions, &(to_float(&1.hours) > @long_session_hours))
    spend = Enum.sum_by(sessions, & &1.cost)
    delivered = Enum.count(sessions, &MapSet.member?(merged, &1.id))

    if length(long) >= 5 and spend > 0 and delivered > 0 do
      long_spend = Enum.sum_by(long, & &1.cost) / spend
      long_delivered = Enum.count(long, &MapSet.member?(merged, &1.id)) / delivered

      if long_spend - long_delivered >= 0.2 do
        finding(
          "long-sessions",
          "Sessions over #{@long_session_hours} h: #{round(long_spend * 100)}% of the spend, #{round(long_delivered * 100)}% of the merges",
          "#{length(long)} sessions longer than #{@long_session_hours} h took #{round(long_spend * 100)}% of the spend and are in #{round(long_delivered * 100)}% of the merged pull requests. Long sessions read more context again on each turn. Compare their tasks before you change how people work.",
          "/delivery"
        )
      end
    end
  end

  # At least 40% of the spend in sessions without a commit or a pull request.
  defp spend_without_commit(total) do
    if total.idle_share != nil and total.idle_share >= 0.4 and total.spend >= 10 do
      finding(
        "spend-without-commit",
        "#{round(total.idle_share * 100)}% of the spend made no commit",
        "Sessions without a commit or a pull request took #{round(total.idle_share * 100)}% of the spend. Research, reviews and operations count here, so check what those sessions did.",
        "/usage"
      )
    end
  end

  defp merged_sessions do
    from(e in Event,
      join: p in Geared.Outcomes.PullRequest,
      on: p.url == fragment("?->>'url'", e.data),
      where: e.kind == "pull_request" and p.state == "merged",
      distinct: true,
      select: e.session_id
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp to_float(%Decimal{} = d), do: Decimal.to_float(d)
  defp to_float(nil), do: 0.0
  defp to_float(n), do: n * 1.0
end
