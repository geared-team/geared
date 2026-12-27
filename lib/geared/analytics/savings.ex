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

  import Ecto.Query, only: [from: 2]
  alias Geared.Repo
  alias Geared.Rollups
  alias Geared.Activity.{Prices, SessionFacts}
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
  and counts in the window of its time. A partial hour can use the stored
  estimate when all events of that session hour fall inside the window.
  """
  def estimates(filters) do
    # If a boundary cuts through a session hour, use one raw calculation
    # for the session. This also covers sessions without usable summaries.
    ids =
      Rollups.all(
        "session_hours",
        filters,
        """
        SELECT DISTINCT r.session_id FROM rows r
        WHERE r.requests > 0 AND (r.session_id IN (#{Rollups.unbuilt()})
          OR ((r.hour < $3 OR r.hour >= $4) AND EXISTS (
            SELECT FROM session_hours h WHERE h.session_id = r.session_id AND h.hour = r.hour
              AND (h.first < $1 OR h.last >= $2)
          )))
        """,
        [],
        hours: true
      )
      |> Enum.map(& &1.session_id)

    edge = load_rows(ids, filters.since, filters.until, Rollups.retention_limit())

    columns =
      for k <- ~w(session_id rule label usd entries)a, do: Enum.map(edge, &Map.fetch!(&1, k))

    show_sessions = not match?(%{visible: [_], person: nil}, filters)

    rules =
      Rollups.all(
        "session_savings",
        filters,
        """
        , x AS (
          SELECT session_id, rule, label, usd, entries FROM rows WHERE session_id <> ALL($14::text[])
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
        columns ++ [ids]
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
            top: if(show_sessions, do: pairs(r[:top_keys], r[:top_usd]), else: []),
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
    do: load_rows(ids, limit, nil, limit)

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
        rule: rule,
        label: label,
        usd: usd,
        entries: n
      })
    end
  end

  # The session columns of the rollup rows of each session (`Geared.Rollups`).
  defp owners(ids) do
    from(f in SessionFacts.merged(),
      where: f.session_id in ^ids,
      select_merge: %{person: max(f.person), root: max(f.root)}
    )
    |> Repo.all()
    |> Map.new(fn f ->
      {f.session_id,
       %{
         root: f.root || f.session_id,
         agent: f.agent,
         team: f.otel_team || f.team,
         person: f.otel_person || f.person
       }}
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
    {requests, items} =
      history(ids, from)
      |> Enum.reduce({%{}, %{}}, fn
        [id, "request", key, time, data, _, _, _, calls], {requests, items} ->
          time = DateTime.from_naive!(time, "Etc/UTC")

          window =
            DateTime.compare(time, since) != :lt and
              (until == nil or DateTime.compare(time, until) == :lt)

          req = request(key, time, data, window)

          {Map.update(requests, id, {calls, [req]}, fn {_, reqs} -> {calls, [req | reqs]} end),
           items}

        [id, _, _, time, _, tool, skill, bytes, _], {requests, items} ->
          row = %{
            time: DateTime.from_naive!(time, "Etc/UTC"),
            tool: tool,
            skill: skill,
            bytes: bytes
          }

          {requests, Map.update(items, id, [row], &[row | &1])}
      end)

    skill_ids = for {id, rows} <- items, Enum.any?(rows, &(&1.tool == "Skill")), do: id
    texts = Skills.session_text_bytes(skill_ids)

    for {id, {calls, reqs}} <- requests do
      items = Enum.reverse(Map.get(items, id, []))

      %{
        id: id,
        requests:
          reqs
          |> Enum.sort_by(&{&1.time, &1.key}, fn {t1, k1}, {t2, k2} ->
            case DateTime.compare(t1, t2) do
              :eq -> k1 <= k2
              order -> order == :lt
            end
          end),
        tool_calls: calls,
        skills:
          for(
            r <- items,
            r.tool == "Skill",
            {name, bytes} <- [skill_size(texts, id, r)],
            bytes,
            do: item(%{r | bytes: bytes}, name || "skill with no name")
          ),
        outputs:
          for(
            r <- items,
            r.tool != "Skill",
            do: item(r, r.tool || "unknown tool")
          )
      }
    end
  end

  # Count all calls before filtering for size. Even a small hook result takes
  # precedence over OpenTelemetry sizes. The parent exec counts nested calls.
  defp history(ids, from) do
    Repo.query!(
      """
      WITH events_for_savings AS MATERIALIZED (
        SELECT session_id, kind, id, time,
          CASE WHEN kind = 'request' THEN jsonb_build_object(
            'model', data->'model',
            'input_tokens', data->'input_tokens',
            'cache_read_tokens', data->'cache_read_tokens',
            'cache_creation_tokens', data->'cache_creation_tokens',
            'output_tokens', data->'output_tokens',
            'cost_usd', data->'cost_usd',
            'cost_estimated', data->'cost_estimated'
          ) END AS request,
          CASE WHEN kind <> 'request' THEN data->>'tool' END AS tool,
          CASE WHEN kind = 'tool_result' THEN data->>'skill' END AS skill,
          CASE WHEN kind <> 'request' THEN coalesce((data->>'result_bytes')::bigint, 0) END AS bytes
        FROM events
        WHERE session_id = ANY($1) AND time >= $2
          AND kind IN ('request', 'tool_result', 'tool_size')
          AND (kind = 'request' OR data->>'exec_call' IS NULL)
      ), calls AS (
        SELECT session_id, count(*) FILTER (WHERE kind = 'tool_result') AS results,
          count(*) FILTER (WHERE kind = 'tool_size') AS sizes
        FROM events_for_savings GROUP BY session_id
      )
      SELECT session_id, kind, id, time, request, tool, skill, bytes, greatest(results, sizes)
      FROM events_for_savings JOIN calls USING (session_id)
      WHERE kind = 'request'
        OR (kind = 'tool_result' AND tool = 'Skill')
        OR (bytes >= $3 AND tool IS DISTINCT FROM 'Skill'
          AND kind = CASE WHEN sizes > 0 THEN 'tool_size' ELSE 'tool_result' END)
      """,
      [ids, DateTime.to_naive(from), @large_output_bytes]
    ).rows
  end

  defp request(key, time, d, window) do
    model = d["model"]
    read = d["cache_read_tokens"] || 0
    list = Prices.estimate(model, d)
    cost = Prices.reported(d)

    %{
      key: key,
      time: time,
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
