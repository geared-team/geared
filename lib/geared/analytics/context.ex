defmodule Geared.Analytics.Context do
  @moduledoc """
  Where the money of coding sessions goes, and what fills the context.

  - Cost by token type: each request's reported cost (Claude Code), or its
    estimate (Codex), split across input, cache read, cache write and
    output in proportion to the list prices. The totals stay the reported
    cost. A model without a price is "unpriced".
  - Cost by session age: requests later in a session read more context, so
    they cost more. Ages are hours since the first event of the session.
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
  Cost and requests of the main threads, of each subagent type and of the
  overhead requests (`Geared.Ingest.Normalize.thread/1`), as
  `%{thread, type, requests, cost}`: main first, then subagents by cost,
  then overhead. A request of a subagent thread with its own session ID
  (`Geared.Activity.SessionFacts`) is a subagent request, with the type of the thread.
  The cost of a thread without a request with a cost is nil, not 0.
  """
  def cost_by_thread(filters) do
    Rollups.all(
      "session_hour_models",
      filters,
      """
      SELECT thread, agent_type AS type, sum(requests) AS requests, sum(cost) AS cost
      FROM rows GROUP BY thread, agent_type
      """
    )
    |> Enum.sort_by(
      &{Map.fetch!(%{"main" => 0, "subagent" => 1, "overhead" => 2}, &1.thread), -(&1.cost || 0)}
    )
  end

  @ages [
    {"under 1 h", 0, 1},
    {"1 to 2 h", 1, 2},
    {"2 to 4 h", 2, 4},
    {"4 to 8 h", 4, 8},
    {"over 8 h", 8, nil}
  ]

  def cost_by_age(filters) do
    rows =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        SELECT age, sum(requests) AS requests, sum(priced) AS priced, sum(cost) AS cost,
          sum(cache_read_tokens) AS read
        FROM rows GROUP BY age
        """
      )
      |> Map.new(&{&1.age, &1})

    for {{label, _from, _to}, i} <- Enum.with_index(@ages, 1) do
      b = rows[i] || %{requests: 0, priced: 0, cost: nil, read: 0}

      %{
        label: label,
        requests: b.requests,
        cost: b.cost || 0,
        cost_per_request: if(b.priced > 0, do: b.cost / b.priced),
        context_per_request: if(b.requests > 0, do: b.read / b.requests)
      }
    end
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
