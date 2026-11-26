defmodule Geared.Analytics.Savings do
  @moduledoc """
  Estimated savings in dollars, each from one rule, with its assumptions
  and the sessions behind it. The prices are the list prices in
  `config :geared, :model_prices`, scaled by the reported cost of each
  request (as on the context page). A request on a model without a list
  price gets no estimate.

  Rules:

  - `:model`: small sessions on a model that has a cheaper alternative in
    `config :geared, :cheaper_models`. The saving is the same tokens at
    the cheaper price. The cheaper model can need more turns, so this is
    an upper bound.
  - `:long`: requests after the context passes a size. The saving is the
    context that the requests would not read again if the person started
    a new session with a summary.
  - `:skills`: the cost to carry each loaded skill through the later
    requests of its session. Geared cannot tell if a session used a skill.
  - `:outputs`: the cost to carry large tool outputs through the later
    requests of their session.

  An item (skill or tool output) is carried by each request after the
  first request that read it, when the context of the request is at least
  the context of that first request. A request with a smaller context did
  not carry it: a subagent, or a session after compaction. No request
  carries more tokens than its cache reads.

  The rules overlap: a request in a long session can also carry a skill.
  The combined total counts each request once, at its largest estimate.

  Each rule is a pure function from the sessions of `sessions/1` to a list
  of entries `%{session, request, usd, label}`, one for each request (and
  item) in the period.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, Prices}
  alias Geared.Analytics.Context

  # Model choice: a small session. Local Claude Code sessions have a median
  # of 2,500 output tokens and 7 tool calls.
  @small_output_tokens 20_000
  @small_tool_calls 15
  @small_minutes 20

  # Long sessions. The median first request of local Claude Code sessions
  # has 48,000 tokens of context (system prompt, tools, project files).
  # The limit is 4 times the context of a new session.
  @long_context 200_000
  @start_tokens 45_000
  @summary_tokens 5_000

  # Large tool outputs.
  @large_output_bytes 40_000
  @kept_tokens 2_000

  @rules [:model, :long, :skills, :outputs]

  def thresholds do
    %{
      small_output_tokens: @small_output_tokens,
      small_tool_calls: @small_tool_calls,
      small_minutes: @small_minutes,
      long_context: @long_context,
      start_tokens: @start_tokens,
      summary_tokens: @summary_tokens,
      large_output_bytes: @large_output_bytes,
      kept_tokens: @kept_tokens
    }
  end

  @doc """
  The estimate of each rule for the filters, and the combined total
  without overlap.
  """
  def estimates(filters) do
    sessions = sessions(filters)

    entries = %{
      model: model_choice(sessions),
      long: long_sessions(sessions),
      skills: skills(sessions),
      outputs: large_outputs(sessions)
    }

    %{
      rules: for(id <- @rules, do: summary(id, entries[id])),
      combined: combined(Map.values(entries))
    }
  end

  @doc """
  The sessions with a request in the period, with all their requests,
  tool call counts, skill loads and large tool outputs up to the end of
  the period. Rows before the period count, because a skill loaded before
  it is still carried in it. Only requests in the period get an estimate.
  """
  def sessions(filters) do
    # A list, not a subquery, so Postgres reads the rows of these sessions
    # through the (kind, session_id, time) index.
    ids =
      from(e in requests(filters),
        where: not is_nil(e.session_id),
        distinct: true,
        select: e.session_id
      )
      |> Repo.all()

    until = filters.until

    requests =
      from(e in Event,
        where: e.kind == "request" and e.session_id in ^ids and e.time < ^until,
        select: %{key: e.id, session: e.session_id, time: e.time, data: e.data}
      )
      |> access(filters)
      |> Repo.all()

    calls =
      from(e in Event,
        where:
          e.kind in ["tool_result", "tool_size"] and e.session_id in ^ids and
            e.time < ^until,
        group_by: [e.session_id, e.kind],
        select: {e.session_id, e.kind, count()}
      )
      |> Repo.all()

    hooked = for {s, "tool_size", _} <- calls, into: MapSet.new(), do: s

    items =
      from(e in Event,
        where:
          e.kind in ["tool_result", "tool_size"] and e.session_id in ^ids and
            e.time < ^until and
            (fragment("?->>'tool'", e.data) == "Skill" or
               fragment("(?->>'result_bytes')::bigint", e.data) >= ^@large_output_bytes),
        select: %{
          session: e.session_id,
          time: e.time,
          kind: e.kind,
          tool: fragment("?->>'tool'", e.data),
          skill: fragment("?->>'skill'", e.data),
          bytes: fragment("coalesce((?->>'result_bytes')::bigint, 0)", e.data)
        }
      )
      |> Repo.all()
      |> Enum.group_by(& &1.session)

    tool_calls =
      Enum.reduce(calls, %{}, fn {s, _kind, n}, acc -> Map.update(acc, s, n, &max(&1, n)) end)

    requests
    |> Enum.group_by(& &1.session)
    |> Enum.map(fn {id, reqs} ->
      rows = Map.get(items, id, [])
      size_kind = if MapSet.member?(hooked, id), do: "tool_size", else: "tool_result"

      %{
        id: id,
        requests:
          reqs |> Enum.map(&request(&1, filters.since)) |> Enum.sort_by(& &1.time, DateTime),
        tool_calls: Map.get(tool_calls, id, 0),
        skills:
          for(
            r <- rows,
            r.kind == "tool_result" and r.tool == "Skill",
            do: item(r, r.skill || "skill with no name")
          ),
        outputs:
          for(
            r <- rows,
            r.kind == size_kind and r.tool != "Skill" and r.bytes >= @large_output_bytes,
            do: item(r, r.tool || "unknown tool")
          )
      }
    end)
  end

  defp request(r, since) do
    d = r.data
    model = d["model"]
    read = d["cache_read_tokens"] || 0
    list = Prices.estimate(model, d)
    cost = d["cost_usd"]

    %{
      key: r.key,
      time: r.time,
      model: model,
      data: d,
      window: DateTime.compare(r.time, since) != :lt,
      read: read,
      context: (d["input_tokens"] || 0) + read + (d["cache_creation_tokens"] || 0),
      output: d["output_tokens"] || 0,
      prices: unit_prices(model),
      scale: if((is_number(cost) and list) && list > 0, do: cost / list, else: 1.0)
    }
  end

  defp item(row, label) do
    %{time: row.time, label: label, tokens: div(row.bytes, Context.bytes_per_token())}
  end

  # The USD price of one token of each type, or nil without a list price.
  defp unit_prices(model) do
    Prices.split(model, %{
      "input_tokens" => 1,
      "cache_read_tokens" => 1,
      "cache_creation_tokens" => 1,
      "output_tokens" => 1
    })
  end

  @doc """
  Small sessions on a model with a cheaper alternative: the difference
  between the list cost of each request and the list cost of the same
  tokens on the cheaper model.
  """
  def model_choice(sessions, cheaper \\ Application.get_env(:geared, :cheaper_models, %{})) do
    for s <- sessions,
        small?(s),
        r <- s.requests,
        r.window,
        alt = cheaper[r.model],
        now = Prices.estimate(r.model, r.data),
        alt_cost = Prices.estimate(alt, r.data),
        now > alt_cost do
      entry(s, r, (now - alt_cost) * r.scale, "#{r.model} to #{alt}")
    end
  end

  @doc "Whether the work of a session is small: few output tokens, few tool calls, short."
  def small?(%{requests: []}), do: false

  def small?(s) do
    minutes = DateTime.diff(List.last(s.requests).time, hd(s.requests).time) / 60

    Enum.sum_by(s.requests, & &1.output) <= @small_output_tokens and
      s.tool_calls <= @small_tool_calls and minutes <= @small_minutes
  end

  @doc """
  Long sessions: a new session starts after the first request whose
  context passes the limit. The new session starts with the start tokens
  and a summary. Each later request reads `min(context at the reset,
  its context) - new session size` fewer tokens at the cache read price.
  The new session writes its context and the summary once, which comes
  off the saving. The new session also grows, but Geared counts only one
  new session, so the estimate is low for very long sessions.
  """
  def long_sessions(sessions), do: Enum.flat_map(sessions, &handoff/1)

  defp handoff(s) do
    fresh = @start_tokens + @summary_tokens

    with {_, [reset | later]} <- Enum.split_while(s.requests, &(&1.context <= @long_context)),
         saved =
           for(r <- later, r.prices, do: {r, read_usd(r, min(reset.context, r.context) - fresh)}),
         [{first, _} | _] <- saved,
         total = Enum.sum_by(saved, &elem(&1, 1)),
         p = first.prices,
         cost =
           (fresh * (p["cache_write"] - p["cache_read"]) + @summary_tokens * p["output"]) *
             first.scale,
         true <- total > cost do
      for {r, usd} <- saved, r.window, do: entry(s, r, usd * (1 - cost / total), nil)
    else
      _ -> []
    end
  end

  @doc "The cost of carrying each loaded skill through the later requests of its session."
  def skills(sessions), do: Enum.flat_map(sessions, &carry(&1, &1.skills))

  @doc """
  The cost of carrying large tool outputs through the later requests of
  their session, less a short answer that a subagent would return.
  """
  def large_outputs(sessions) do
    Enum.flat_map(sessions, fn s ->
      carry(s, for(o <- s.outputs, do: %{o | tokens: max(o.tokens - @kept_tokens, 0)}))
    end)
  end

  defp carry(s, items) do
    items =
      for i <- items, first = Enum.find(s.requests, &DateTime.after?(&1.time, i.time)) do
        Map.put(i, :first, first)
      end

    for r <- s.requests,
        r.window and r.prices,
        carried = Enum.filter(items, &carried?(&1, r)),
        carried != [],
        total = Enum.sum_by(carried, & &1.tokens),
        total > 0,
        i <- carried do
      entry(s, r, read_usd(r, i.tokens * min(1.0, r.read / total)), i.label)
    end
  end

  defp carried?(item, r),
    do: DateTime.after?(r.time, item.first.time) and r.context >= item.first.context

  defp read_usd(r, tokens), do: max(min(tokens, r.read), 0) * r.prices["cache_read"] * r.scale

  defp entry(s, r, usd, label), do: %{session: s.id, request: r.key, usd: usd, label: label}

  @doc "The total, sessions, top sessions and top labels of the entries of one rule."
  def summary(id, entries) do
    by_session = sum_by_key(entries, & &1.session)

    %{
      id: id,
      usd: Enum.sum_by(entries, & &1.usd),
      sessions: map_size(by_session),
      top: by_session |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.take(5),
      labels:
        entries
        |> Enum.reject(&is_nil(&1.label))
        |> sum_by_key(& &1.label)
        |> Enum.sort_by(&(-elem(&1, 1)))
        |> Enum.take(3)
    }
  end

  @doc """
  The combined total of several rules: each request counts once, at the
  largest estimate of one rule.
  """
  def combined(entry_lists) do
    entry_lists
    |> Enum.flat_map(&sum_by_key(&1, fn e -> e.request end))
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sum_by(fn {_, usd} -> Enum.max(usd) end)
  end

  defp sum_by_key(entries, key) do
    Enum.reduce(entries, %{}, fn e, acc -> Map.update(acc, key.(e), e.usd, &(&1 + e.usd)) end)
  end
end
