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
    The size of a skill is `body_bytes` of the skill in the latest skill
    list of the session (`Geared.Analytics.Skills.session_text_bytes/1`).
    Without it, the Skill tool result counts when it holds the text
    (`Geared.Analytics.Skills.result_text_bytes/1`), else the load has no
    size and no estimate. Claude Code puts only a short line in the result.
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
  alias Geared.Repo
  alias Geared.Rollups
  alias Geared.Activity.{Event, Prices, SessionFacts}
  alias Geared.Analytics.{Context, Skills}
  alias Geared.Ingest.Normalize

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
  without overlap. Each request gets its estimates from its whole session,
  and counts in the window of its time. The whole hours come from
  `session_savings`. The requests outside whole hours and the sessions that
  the job did not build get their estimates here, from their raw rows.
  """
  def estimates(filters) do
    {h1, h2} = Rollups.split(filters)

    # The sessions with a request outside the stored hours.
    outside =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT DISTINCT session_id, session_id IN (#{Rollups.unbuilt()}) AS unbuilt FROM rows
        WHERE requests > 0 AND (hour < $3 OR hour >= $4 OR session_id IN (#{Rollups.unbuilt()}))
        """,
        [],
        hours: true
      )

    ids = Enum.map(outside, & &1.session_id)
    unbuilt = for(%{unbuilt: true, session_id: id} <- outside, into: MapSet.new(), do: id)

    edge =
      ids
      |> load_rows(filters.since, filters.until, Rollups.retention_limit())
      |> Enum.filter(fn r ->
        MapSet.member?(unbuilt, r.session_id) or DateTime.compare(r.hour_at, h1) == :lt or
          DateTime.compare(r.hour_at, h2) != :lt
      end)

    columns =
      for k <- ~w(session_id rule label usd entries)a, do: Enum.map(edge, &Map.fetch!(&1, k))

    rules =
      Rollups.all(
        "session_savings",
        filters,
        """
        , x AS (
          SELECT session_id, rule, label, usd, entries FROM rows
          UNION ALL
          SELECT * FROM unnest($9::text[], $10::text[], $11::text[], $12::float8[], $13::int[])
        ), s AS (
          SELECT rule, session_id, sum(usd) AS usd FROM x WHERE entries > 0 GROUP BY 1, 2
        ), l AS (
          SELECT rule, label, sum(usd) AS usd FROM x WHERE label IS NOT NULL GROUP BY 1, 2
        )
        SELECT rule, sum(usd) AS usd, count(*) AS sessions,
          (SELECT array_agg(t.session_id ORDER BY t.usd DESC, t.session_id)
            FROM (SELECT * FROM s s2 WHERE s2.rule = s.rule ORDER BY usd DESC, session_id LIMIT 5) t) AS top_keys,
          (SELECT array_agg(t.usd ORDER BY t.usd DESC, t.session_id)
            FROM (SELECT * FROM s s2 WHERE s2.rule = s.rule ORDER BY usd DESC, session_id LIMIT 5) t) AS top_usd,
          (SELECT array_agg(t.label ORDER BY t.usd DESC, t.label)
            FROM (SELECT * FROM l WHERE l.rule = s.rule ORDER BY usd DESC, label LIMIT 3) t) AS label_keys,
          (SELECT array_agg(t.usd ORDER BY t.usd DESC, t.label)
            FROM (SELECT * FROM l WHERE l.rule = s.rule ORDER BY usd DESC, label LIMIT 3) t) AS label_usd
        FROM s GROUP BY rule
        """,
        columns
      )
      |> Map.new(&{&1.rule, &1})

    %{
      rules:
        for id <- @rules do
          r = rules[Atom.to_string(id)] || %{usd: 0, sessions: 0}

          %{
            id: id,
            usd: r.usd,
            sessions: r.sessions,
            top: pairs(r[:top_keys], r[:top_usd]),
            labels: pairs(r[:label_keys], r[:label_usd])
          }
        end,
      combined: (rules["combined"] || %{usd: 0}).usd
    }
  end

  defp pairs(nil, _), do: []
  defp pairs(keys, usd), do: Enum.zip(keys, usd)

  @doc """
  The rows of `session_savings` for whole sessions, from their raw rows
  since `limit`: the estimate of each rule and label for each hour, and
  the combined estimate (rule "combined") for each hour.
  """
  def rows(ids, limit),
    do: ids |> load_rows(limit, nil, limit) |> Enum.map(&Map.delete(&1, :hour_at))

  defp load_rows(ids, since, until, limit) do
    ids
    |> Enum.chunk_every(16)
    |> Enum.flat_map(fn batch ->
      sessions = load(batch, since, until, limit)
      owners = owners(Enum.map(sessions, & &1.id))
      Enum.flat_map(sessions, &session_rows(&1, owners))
    end)
  end

  defp session_rows(s, owners) do
    # Sum the items of each rule before comparing rules for the same request.
    {by_rule, best} =
      Enum.reduce(entries(s), {[], %{}}, fn {rule, entries}, {rows, best} ->
        {labels, requests} =
          Enum.reduce(entries, {%{}, %{}}, fn e, {labels, requests} ->
            at = Rollups.floor_hour(e.time)

            labels =
              Map.update(labels, {at, e.label}, {e.usd, 1}, fn {usd, n} ->
                {usd + e.usd, n + 1}
              end)

            requests = Map.update(requests, {at, e.request}, e.usd, &(&1 + e.usd))
            {labels, requests}
          end)

        rows =
          Enum.reduce(labels, rows, fn {{at, label}, {usd, n}}, acc ->
            [{s.id, at, Atom.to_string(rule), label, usd, n} | acc]
          end)

        {rows, Map.merge(best, requests, fn _, a, b -> max(a, b) end)}
      end)

    combined =
      for {at, usd} <- Enum.group_by(best, fn {{at, _}, _} -> at end, &elem(&1, 1)) do
        {s.id, at, "combined", nil, Enum.sum(usd), length(usd)}
      end

    for {session, at, rule, label, usd, n} <- by_rule ++ combined do
      Map.merge(owners[session], %{
        session_id: session,
        hour: DateTime.to_naive(at),
        hour_at: at,
        rule: rule,
        label: label,
        usd: usd,
        entries: n
      })
    end
  end

  # The session columns of the rollup rows of each session (`Geared.Rollups`).
  defp owners(ids) do
    Repo.query!(
      "SELECT session_id, coalesce(root, session_id), agent, coalesce(otel_team, team), coalesce(otel_person, person) FROM (#{SessionFacts.merged_sql("SELECT unnest($1::text[])")}) f",
      [ids]
    ).rows
    |> Map.new(fn [id, root, agent, team, person] ->
      {id, %{root: root, agent: agent, team: team, person: person}}
    end)
  end

  defp entries(s) do
    [
      model: model_choice([s]),
      long: handoff(s),
      skills: carry(s, s.skills),
      outputs: output_entries(s)
    ]
  end

  @doc """
  The sessions with a request in the filters, with all their requests,
  tool call counts, skill loads and large tool outputs. Only the requests
  in the window get an estimate, but the rows of the whole session count:
  a skill loaded before the window is still carried in it.
  """
  def sessions(filters) do
    "session_hours"
    |> Rollups.all(filters, "SELECT DISTINCT session_id FROM rows WHERE requests > 0")
    |> Enum.map(& &1.session_id)
    |> load(filters.since, filters.until)
  end

  # Whole sessions, from their rows since `from`. A request in
  # `[since, until)` gets an estimate, every request when `until` is nil.
  defp load(ids, since, until, from \\ Rollups.retention_limit())
  defp load([], _since, _until, _from), do: []

  defp load(ids, since, until, from) do
    window = fn r ->
      DateTime.compare(r.time, since) != :lt and
        (until == nil or DateTime.compare(r.time, until) == :lt)
    end

    requests =
      from(e in Event,
        where: e.kind == "request" and e.session_id in ^ids and e.time >= ^from,
        select: %{key: e.id, session: e.session_id, time: e.time, data: e.data}
      )
      |> Repo.all()

    # The MCP rows of a Codex `exec` call are not calls of their own: the
    # `exec` row counts the call (`Geared.Ingest.Hook`).
    calls =
      from(e in Event,
        where:
          e.kind in ["tool_result", "tool_size"] and e.session_id in ^ids and e.time >= ^from and
            is_nil(fragment("?->>'exec_call'", e.data)),
        group_by: [e.session_id, e.kind],
        select: {e.session_id, e.kind, count()}
      )
      |> Repo.all()

    hooked = for {s, "tool_size", _} <- calls, into: MapSet.new(), do: s

    items =
      from(e in Event,
        where:
          e.kind in ["tool_result", "tool_size"] and e.session_id in ^ids and e.time >= ^from and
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

    texts = Skills.session_text_bytes(Map.keys(items))

    requests
    |> Enum.group_by(& &1.session)
    |> Enum.map(fn {id, reqs} ->
      rows = Map.get(items, id, [])
      size_kind = if MapSet.member?(hooked, id), do: "tool_size", else: "tool_result"

      %{
        id: id,
        requests:
          reqs
          |> Enum.map(&request(&1, window.(&1)))
          |> Enum.sort_by(&{&1.time, &1.key}, fn {t1, k1}, {t2, k2} ->
            case DateTime.compare(t1, t2) do
              :eq -> k1 <= k2
              order -> order == :lt
            end
          end),
        tool_calls: Map.get(tool_calls, id, 0),
        skills:
          for(
            r <- rows,
            r.kind == "tool_result" and r.tool == "Skill",
            {name, bytes} <- [skill_size(texts, id, r)],
            bytes,
            do: item(%{r | bytes: bytes}, name || "skill with no name")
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

  defp request(r, window) do
    d = r.data
    model = d["model"]
    read = d["cache_read_tokens"] || 0
    list = Prices.estimate(model, d)
    cost = Prices.reported(d)

    %{
      key: r.key,
      time: r.time,
      model: model,
      data: d,
      window: window,
      read: read,
      context: (d["input_tokens"] || 0) + read + (d["cache_creation_tokens"] || 0),
      output: d["output_tokens"] || 0,
      prices: unit_prices(model),
      scale: if((is_number(cost) and list) && list > 0, do: cost / list, else: 1.0)
    }
  end

  # The name and the size of a loaded skill, of the module doc.
  defp skill_size(texts, id, row) do
    name = Normalize.skill_name(row.skill)
    {name, texts[{id, name}] || Skills.result_text_bytes(row.bytes)}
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
    Enum.flat_map(sessions, &output_entries/1)
  end

  defp output_entries(s) do
    carry(s, for(o <- s.outputs, do: %{o | tokens: max(o.tokens - @kept_tokens, 0)}))
  end

  defp carry(s, items) do
    items =
      for i <- items, first = Enum.find(s.requests, &DateTime.after?(&1.time, i.time)) do
        Map.put(i, :first, first)
      end

    s.requests
    |> Stream.filter(&(&1.window and &1.prices))
    |> Stream.flat_map(fn r ->
      carried = Enum.filter(items, &carried?(&1, r))
      total = Enum.sum_by(carried, & &1.tokens)

      for i <- carried, total > 0 do
        entry(s, r, read_usd(r, i.tokens * min(1.0, r.read / total)), i.label)
      end
    end)
  end

  defp carried?(item, r),
    do: DateTime.after?(r.time, item.first.time) and r.context >= item.first.context

  defp read_usd(r, tokens), do: max(min(tokens, r.read), 0) * r.prices["cache_read"] * r.scale

  defp entry(s, r, usd, label),
    do: %{session: s.id, request: r.key, time: r.time, usd: usd, label: label}
end
