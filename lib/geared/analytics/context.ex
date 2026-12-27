defmodule Geared.Analytics.Context do
  @moduledoc """
  Where the money of coding sessions goes, and what fills the context.

  - Cost by token type: each request's reported cost (Claude Code), or its
    estimate (Codex), split across input, cache read, cache write and
    output in proportion to the list prices. The totals stay the reported
    cost. A model without a price is "unpriced".
  - Context by tool: the bytes that each tool added to the context. The
    hook measures every agent. Claude Code also reports sizes in
    OpenTelemetry, which Geared uses for a session without hook sizes.
    About 4 bytes make one token.
  - Skills: what the Skill tool loaded (Claude Code). The skill name comes
    from the tool parameters, when Claude Code sends them. The size of the
    skill text comes from the skill list of the session (`skills/1`).

  Geared does not know when an agent compacts its context, so it shows
  what entered the context, not how long it stayed.
  """

  alias Geared.Rollups
  alias Geared.Analytics.Skills

  @bytes_per_token 4
  def bytes_per_token, do: @bytes_per_token

  @split [
    input: "split_input",
    cache_read: "split_cache_read",
    cache_write: "split_cache_write",
    output: "split_output",
    unpriced: "unpriced"
  ]

  @doc """
  The cost split by token type. `Geared.Rollups` splits each request with
  the rule of `Geared.Activity.Prices.split/2` when it builds the rows.
  When the filters have requests and none of them has a cost, the cost of
  each type is nil: Geared does not know it, and it is not 0. Without
  requests, the cost is 0.
  """
  def cost_by_type(filters) do
    [row] =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        SELECT #{Enum.map_join(@split, ", ", fn {key, column} -> "CASE WHEN sum(requests) > 0 AND sum(priced) = 0 THEN NULL ELSE coalesce(sum(#{column}), 0) END AS #{key}" end)}
        FROM rows
        """
      )

    Map.new(row, fn {k, v} -> {Atom.to_string(k), v && v * 1.0} end)
  end

  @doc """
  Bytes and calls of each tool: the hook sizes, and the OpenTelemetry sizes
  of the sessions without hook sizes.
  """
  def context_by_tool(filters) do
    sizes =
      Rollups.all(
        "session_hour_tools",
        filters,
        """
        SELECT tool, sum(size_calls + CASE WHEN hooked THEN 0 ELSE result_calls END) AS calls,
          sum(size_bytes + CASE WHEN hooked THEN 0 ELSE result_bytes END) AS bytes
        FROM rows GROUP BY tool
        HAVING sum(size_calls + CASE WHEN hooked THEN 0 ELSE result_calls END) > 0
        """
      )

    total = Enum.sum_by(sizes, & &1.bytes)

    sizes
    |> Enum.map(fn t ->
      Map.merge(t, %{
        tokens: div(t.bytes, @bytes_per_token),
        per_call: if(t.calls > 0, do: div(t.bytes, t.calls), else: 0),
        share: if(total > 0, do: t.bytes / total)
      })
    end)
    |> Enum.sort_by(&(-&1.bytes))
  end

  @doc """
  The Skill tool loads of each skill: `loads`, `sessions` and
  `tokens_per_load`. The size of one load is `body_bytes` of the skill in
  the latest skill list of the session, else a Skill tool result that holds
  the text (`Geared.Analytics.Skills.result_text_bytes/1`). Claude Code puts
  only a short line in the result, so the result size is not the size of
  the skill text. `tokens_per_load` is the mean of the loads with a size,
  nil when no load has one.
  """
  def skills(filters) do
    rows =
      Rollups.all(
        "session_hour_tools",
        filters,
        """
        SELECT session_id, skill, sum(calls) AS loads, sum(result_calls) AS result_calls,
          sum(result_bytes) AS result_bytes
        FROM rows WHERE tool = 'Skill' AND calls > 0 GROUP BY 1, 2
        """
      )

    texts = rows |> Enum.map(& &1.session_id) |> Skills.session_text_bytes()

    rows
    |> Enum.map(fn r ->
      result = if r.result_calls > 0, do: div(r.result_bytes, r.result_calls)
      Map.put(r, :bytes, texts[{r.session_id, r.skill}] || Skills.result_text_bytes(result))
    end)
    |> Enum.group_by(& &1.skill)
    |> Enum.map(fn {skill, group} ->
      sized = Enum.filter(group, & &1.bytes)
      loads = Enum.sum_by(sized, & &1.loads)

      %{
        skill: skill,
        loads: Enum.sum_by(group, & &1.loads),
        sessions: group |> Enum.uniq_by(& &1.session_id) |> length(),
        tokens_per_load:
          if(loads > 0,
            do: div(div(Enum.sum_by(sized, &(&1.loads * &1.bytes)), loads), @bytes_per_token)
          )
      }
    end)
    |> Enum.sort_by(&{-&1.loads, &1.skill || ""})
  end

  @doc "Tool result sizes with all calls in the denominator, including calls with no reported size."
  def tool_sizes(filters) do
    Rollups.all("session_hour_tools", filters, """
    SELECT tool, sum(#{Geared.Analytics.Mcp.calls_sql()}) AS calls,
      sum(size_calls + CASE WHEN hooked THEN 0 ELSE result_calls END) AS sized,
      sum(size_bytes + CASE WHEN hooked THEN 0 ELSE result_bytes END) AS bytes
    FROM rows WHERE tool IS DISTINCT FROM 'Skill' GROUP BY tool
    """)
  end

  def skill_sizes(filters) do
    rows =
      Rollups.all("session_hour_tools", filters, """
      SELECT session_id, skill, sum(calls) AS calls, sum(result_calls) AS results, sum(result_bytes) AS bytes
      FROM rows WHERE tool = 'Skill' AND calls > 0 GROUP BY session_id, skill
      """)

    texts = Skills.session_text_bytes(Enum.map(rows, & &1.session_id))

    for r <- rows do
      result = if r.results > 0, do: div(r.bytes, r.results)
      bytes = texts[{r.session_id, r.skill}] || Skills.result_text_bytes(result)
      name = Geared.Ingest.Normalize.skill_name(r.skill)

      %{
        name: name,
        calls: r.calls,
        sized: if(bytes, do: r.calls, else: 0),
        bytes: (bytes || 0) * r.calls
      }
    end
  end
end
