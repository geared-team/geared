defmodule Geared.Analytics.Profile do
  @moduledoc """
  The agent profile of a person or a team: which agents, models, MCP
  servers, slash commands and subagent types they use, in which permission
  mode they work, and how many tool calls a rule approves without a
  prompt. Each function reads one rollup (`Geared.Rollups`), so the team,
  person and agent filters apply as on every page.

  - Agents and models (`session_hour_models`): the sessions with a request
    to the model, and the spend. A session that uses two models counts for
    both, so the shares of sessions can add up to more than 100%.
  - MCP servers (`session_hour_tools`): the server is the second part of
    the tool name `mcp__<server>__<tool>`, which Claude Code sends. A tool
    without this name is not an MCP tool here.
  - Slash commands (`session_turns`): the command of each human turn that
    started in the window. Claude Code sends the name of a built-in command
    (for example `compact`). It sends `custom` or `mcp` for the commands of
    a project or an MCP server, so these are one name each.
  - Subagent types (`session_hour_models`): the type of each subagent
    thread (`Geared.Ingest.Normalize.thread/1`).
  - Permission mode (`session_turns`): the mode of each human turn of an
    interactive session, from the hook prompt. A turn without the hook has
    no mode.
  - Auto-approve share (`session_hour_decisions`): the approvals that a
    rule gave (the configuration or a hook), divided by all approvals.
  """

  alias Geared.Rollups

  @doc "The profile for the filters. See the module doc."
  def profile(filters) do
    models = models(filters)
    sessions = models |> Enum.flat_map(& &1.roots) |> Enum.uniq() |> length()
    spend = Enum.sum_by(models, & &1.spend)

    %{
      sessions: sessions,
      spend: spend,
      models:
        models
        |> Enum.map(fn m ->
          m
          |> Map.delete(:roots)
          |> Map.merge(%{
            sessions: length(m.roots),
            session_share: share(length(m.roots), sessions),
            spend_share: share(m.spend, spend)
          })
        end)
        |> Enum.sort_by(&{-&1.spend, -&1.sessions}),
      mcp: mcp(filters),
      commands: commands(filters),
      subagents: subagents(filters),
      modes: modes(filters),
      approvals: approvals(filters)
    }
  end

  @doc """
  The fleet of a team view: the sessions and the spend of each agent and
  model for each `bucket` (`"day"` or `"week"`) in the dashboard time zone,
  and the counts of the distinct MCP servers, slash commands and subagent
  types in use. Returns `%{buckets, rows, mcp, commands, subagents}`, with
  `rows` as `%{bucket, agent, model, sessions, spend}`. Buckets without data
  are in `buckets`, so every series has the same length. One query reads
  the models and the subagent types, because `session_hour_models` has no
  day rows and is slow over a long window.
  """
  def fleet(filters, bucket) when bucket in ["day", "week"] do
    tz = Geared.Analytics.timezone()

    {models, subagents} =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        SELECT false AS subagent, date_trunc($9, (hour AT TIME ZONE 'UTC') AT TIME ZONE $10) AS bucket,
          agent, model, count(DISTINCT root) AS sessions, coalesce(sum(cost), 0) AS spend
        FROM rows WHERE model IS NOT NULL GROUP BY 2, 3, 4
        UNION ALL
        SELECT DISTINCT true, NULL::timestamp, NULL, coalesce(agent_type, 'unknown'), 0, 0
        FROM rows WHERE thread = 'subagent'
        """,
        [bucket, tz]
      )
      |> Enum.split_with(&(not &1.subagent))

    buckets =
      Geared.Repo.query!(
        "SELECT generate_series(date_trunc($3, $1::timestamptz AT TIME ZONE $4), date_trunc($3, $2::timestamptz AT TIME ZONE $4), ('1 ' || $3)::interval)",
        [filters.since, filters.until, bucket, tz]
      ).rows
      |> Enum.map(fn [b] -> NaiveDateTime.truncate(b, :second) end)

    %{
      buckets: buckets,
      rows:
        for(
          r <- models,
          do: %{
            bucket: NaiveDateTime.truncate(r.bucket, :second),
            agent: r.agent,
            model: r.model,
            sessions: r.sessions,
            spend: r.spend
          }
        ),
      mcp: length(mcp(filters)),
      commands: length(commands(filters)),
      subagents: length(subagents)
    }
  end

  defp models(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      SELECT agent, model, array_agg(DISTINCT root) AS roots, coalesce(sum(cost), 0) AS spend
      FROM rows WHERE model IS NOT NULL GROUP BY agent, model
      """
    )
  end

  defp mcp(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT split_part(tool, '__', 2) AS server, sum(calls)::bigint AS calls, count(DISTINCT root) AS sessions
      FROM rows WHERE tool LIKE 'mcp\\_\\_%' AND split_part(tool, '__', 2) <> ''
      GROUP BY 1 ORDER BY 2 DESC, 1
      """
    )
  end

  defp commands(filters) do
    Rollups.all(
      "session_turns",
      filters,
      """
      SELECT command_name AS name, max(command_source) AS source, count(*) AS turns
      FROM rows WHERE command_name IS NOT NULL AND started_at >= $1 AND started_at < $2
      GROUP BY 1 ORDER BY 3 DESC, 1
      """
    )
  end

  defp subagents(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      SELECT coalesce(agent_type, 'unknown') AS type, count(DISTINCT root) AS sessions,
        sum(requests)::bigint AS requests, coalesce(sum(cost), 0) AS spend
      FROM rows WHERE thread = 'subagent' GROUP BY 1 ORDER BY 4 DESC, 1
      """
    )
  end

  defp modes(filters) do
    rows =
      Rollups.all(
        "session_turns",
        filters,
        """
        SELECT permission_mode AS mode, count(*) AS turns FROM rows
        WHERE interactive AND permission_mode IS NOT NULL AND started_at >= $1 AND started_at < $2
        GROUP BY 1 ORDER BY 2 DESC, 1
        """
      )

    total = Enum.sum_by(rows, & &1.turns)
    Enum.map(rows, &Map.put(&1, :share, share(&1.turns, total)))
  end

  defp approvals(filters) do
    [row] =
      Rollups.all(
        "session_hour_decisions",
        filters,
        """
        SELECT coalesce(sum(by_user), 0)::bigint AS by_hand, coalesce(sum(automatic), 0)::bigint AS by_rule
        FROM rows
        """
      )

    Map.put(row, :share, share(row.by_rule, row.by_rule + row.by_hand))
  end

  defp share(_part, total) when total == 0, do: nil
  defp share(part, total), do: part / total
end
