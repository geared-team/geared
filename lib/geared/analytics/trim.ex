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
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.{Analytics, Repo}
  alias Geared.Activity.Event
  alias Geared.Analytics.{Delivery, Permissions}

  @long_session_hours 4

  def findings(filters) do
    coverage = Delivery.hook_coverage(filters)
    hooks_ok? = coverage.otel_sessions == 0 or coverage.with_hook / coverage.otel_sessions >= 0.8
    summary = Analytics.summary(filters)

    [
      hook_coverage(coverage),
      permission_prompts(filters),
      tool_failures(summary.tool_results),
      context(summary.tokens),
      hooks_ok? && long_sessions(filters),
      hooks_ok? && spend_without_commit(filters)
    ]
    |> List.flatten()
    |> Enum.filter(&is_map/1)
  end

  defp finding(id, title, detail, link), do: %{id: id, title: title, detail: detail, link: link}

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
  defp context(tokens) do
    total = tokens |> Map.values() |> Enum.sum()
    read = tokens["cache_read_tokens"] || 0

    if total > 1_000_000 and read / total >= 0.9 do
      finding(
        "context",
        "Most tokens are context read again",
        "#{round(read / total * 100)}% of the tokens were cache reads: context that long sessions read again on each turn. Shorter sessions and handoffs keep it small.",
        "/usage"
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
  defp spend_without_commit(filters) do
    total = Analytics.overview(filters).total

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
