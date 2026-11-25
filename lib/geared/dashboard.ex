defmodule Geared.Dashboard do
  @moduledoc """
  Aggregates for the dashboard.

  Only delta-temporality points are summed (the Claude Code default). Summing
  cumulative points would count the same usage many times.
  """

  import Ecto.Query

  alias Geared.Repo
  alias Geared.Telemetry.{Event, MetricPoint}

  @delta 1

  def summary(filters) do
    %{
      sessions: active_sessions(filters),
      cost: total(filters, "claude_code.cost.usage"),
      cost_by_model: sum_by(filters, "claude_code.cost.usage", "model"),
      cost_by_team: sum_by(filters, "claude_code.cost.usage", "team.name"),
      tokens: Map.new(sum_by(filters, "claude_code.token.usage", "type")),
      lines: Map.new(sum_by(filters, "claude_code.lines_of_code.count", "type")),
      commits: total(filters, "claude_code.commit.count"),
      pull_requests: total(filters, "claude_code.pull_request.count"),
      decisions: Map.new(sum_by(filters, "claude_code.code_edit_tool.decision", "decision")),
      active_time: Map.new(sum_by(filters, "claude_code.active_time.total", "type")),
      tool_results: tool_results(filters),
      api_errors: count_events(filters, "claude_code.api_error"),
      recent_sessions: recent_sessions(filters)
    }
  end

  def teams do
    from(p in MetricPoint,
      where: not is_nil(fragment("?->>'team.name'", p.attributes)),
      distinct: true,
      select: fragment("?->>'team.name'", p.attributes),
      order_by: fragment("?->>'team.name'", p.attributes)
    )
    |> Repo.all()
  end

  defp points(filters, name) do
    MetricPoint
    |> where([p], p.name == ^name and p.temporality == @delta)
    |> scope(filters)
  end

  defp scope(query, %{since: since, team: team}) do
    query = where(query, [r], r.time >= ^since)

    if team,
      do: where(query, [r], fragment("?->>'team.name'", r.attributes) == ^team),
      else: query
  end

  defp total(filters, name) do
    Repo.one(from p in points(filters, name), select: coalesce(sum(p.value), 0.0))
  end

  defp sum_by(filters, name, key) do
    from(p in points(filters, name),
      group_by: selected_as(:key),
      select: {selected_as(fragment("?->>?", p.attributes, ^key), :key), sum(p.value)},
      order_by: [desc: sum(p.value)]
    )
    |> Repo.all()
  end

  defp active_sessions(filters) do
    from(p in MetricPoint, where: p.temporality == @delta, select: count(p.session_id, :distinct))
    |> scope(filters)
    |> Repo.one()
  end

  defp count_events(filters, name) do
    from(e in Event, where: e.name == ^name, select: count(e.id))
    |> scope(filters)
    |> Repo.one()
  end

  defp tool_results(filters) do
    from(e in Event,
      where: e.name == "claude_code.tool_result",
      group_by: selected_as(:tool),
      select: %{
        tool: selected_as(fragment("?->>'tool_name'", e.attributes), :tool),
        calls: count(e.id),
        failures:
          selected_as(
            filter(count(e.id), fragment("?->>'success' = 'false'", e.attributes)),
            :failures
          )
      },
      order_by: [desc: selected_as(:failures), desc: count(e.id)]
    )
    |> scope(filters)
    |> Repo.all()
  end

  defp recent_sessions(filters) do
    from(p in MetricPoint,
      where: p.temporality == @delta and not is_nil(p.session_id),
      group_by: p.session_id,
      select: %{
        session_id: p.session_id,
        team: max(fragment("?->>'team.name'", p.attributes)),
        started: min(p.time),
        last_seen: max(p.time),
        cost: filter(sum(p.value), p.name == "claude_code.cost.usage"),
        tokens: filter(sum(p.value), p.name == "claude_code.token.usage"),
        lines_added:
          filter(
            sum(p.value),
            p.name == "claude_code.lines_of_code.count" and
              fragment("?->>'type'", p.attributes) == "added"
          ),
        commits: filter(sum(p.value), p.name == "claude_code.commit.count"),
        user_seconds:
          filter(
            sum(p.value),
            p.name == "claude_code.active_time.total" and
              fragment("?->>'type'", p.attributes) == "user"
          ),
        cli_seconds:
          filter(
            sum(p.value),
            p.name == "claude_code.active_time.total" and
              fragment("?->>'type'", p.attributes) == "cli"
          )
      },
      order_by: [desc: max(p.time)],
      limit: 20
    )
    |> scope(filters)
    |> Repo.all()
  end
end
