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
    from the tool parameters, when Claude Code sends them.

  Geared does not know when an agent compacts its context, so it shows
  what entered the context, not how long it stayed.
  """

  alias Geared.Rollups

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

  def skills(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT skill, sum(calls) AS loads, count(DISTINCT session_id) AS sessions,
        sum(result_bytes) AS bytes
      FROM rows WHERE tool = 'Skill' AND calls > 0 GROUP BY skill
      """
    )
    |> Enum.map(fn s ->
      Map.put(s, :tokens_per_load, div(div(s.bytes, max(s.loads, 1)), @bytes_per_token))
    end)
    |> Enum.sort_by(&(-&1.bytes))
  end
end
