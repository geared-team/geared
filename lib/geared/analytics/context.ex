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

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, Prices, SessionFacts}

  @bytes_per_token 4
  @unit_tokens %{
    "input_tokens" => 1,
    "cache_read_tokens" => 1,
    "cache_creation_tokens" => 1,
    "output_tokens" => 1
  }

  def bytes_per_token, do: @bytes_per_token

  # A part of the requests with a list price, scaled by the reported cost.
  defmacrop split_sum(r, part) do
    quote do
      coalesce(
        sum(
          fragment(
            "CASE WHEN ? AND ? > 0 THEN ? * coalesce(? / ?, 1.0) END",
            unquote(r).priced,
            unquote(r).estimate,
            unquote(part),
            unquote(r).cost,
            unquote(r).estimate
          )
        ),
        0.0
      )
    end
  end

  def cost_by_type(filters) do
    # The list prices go to Postgres as a table, so the split runs there,
    # with the rule of `Geared.Activity.Prices.split/2` for each request.
    prices =
      for {model, _} <- Application.get_env(:geared, :model_prices, %{}),
          p = Prices.split(model, @unit_tokens),
          do: {model, p["input"], p["cache_read"], p["cache_write"], p["output"]}

    columns = for i <- 0..4, do: Enum.map(prices, &elem(&1, i))

    parts =
      from(e in requests(filters),
        left_join:
          p in fragment(
            "SELECT * FROM unnest(?::text[], ?::float8[], ?::float8[], ?::float8[], ?::float8[]) AS p(model, input, cache_read, cache_write, output)",
            ^Enum.at(columns, 0),
            ^Enum.at(columns, 1),
            ^Enum.at(columns, 2),
            ^Enum.at(columns, 3),
            ^Enum.at(columns, 4)
          ),
        on: p.model == fragment("?->>'model'", e.data),
        select: %{
          cost: cost_sql(e.data),
          priced: not is_nil(p.model),
          input: fragment("coalesce((?->>'input_tokens')::float8, 0) * ?", e.data, p.input),
          cache_read:
            fragment("coalesce((?->>'cache_read_tokens')::float8, 0) * ?", e.data, p.cache_read),
          cache_write:
            fragment(
              "coalesce((?->>'cache_creation_tokens')::float8, 0) * ?",
              e.data,
              p.cache_write
            ),
          output: fragment("coalesce((?->>'output_tokens')::float8, 0) * ?", e.data, p.output)
        }
      )

    from(r in subquery(parts),
      select: %{
        estimate: fragment("? + ? + ? + ?", r.input, r.cache_read, r.cache_write, r.output),
        cost: r.cost,
        priced: r.priced,
        input: r.input,
        cache_read: r.cache_read,
        cache_write: r.cache_write,
        output: r.output
      }
    )
    |> subquery()
    |> select([r], %{
      "input" => split_sum(r, r.input),
      "cache_read" => split_sum(r, r.cache_read),
      "cache_write" => split_sum(r, r.cache_write),
      "output" => split_sum(r, r.output),
      "unpriced" =>
        coalesce(
          sum(fragment("CASE WHEN NOT ? OR ? <= 0 THEN ? END", r.priced, r.estimate, r.cost)),
          0.0
        )
    })
    |> Repo.one()
  end

  @doc """
  Cost and requests of the main threads, of each subagent type and of the
  overhead requests (`Geared.Ingest.Normalize.thread/1`), as
  `%{thread, type, requests, cost}`: main first, then subagents by cost,
  then overhead. A request of a subagent thread with its own session ID
  (`Query.threads/1`) is a subagent request, with the type of the thread.
  """
  def cost_by_thread(filters) do
    from(e in requests(filters),
      left_join: t in subquery(threads(filters)),
      on: t.thread == e.session_id,
      group_by: [selected_as(:class), selected_as(:subagent_type)],
      select: %{
        thread:
          selected_as(
            fragment(
              "CASE WHEN ? IS NOT NULL THEN 'subagent' ELSE coalesce(?->>'thread', 'main') END",
              t.root,
              e.data
            ),
            :class
          ),
        type: selected_as(coalesce(fragment("?->>'agent_type'", e.data), t.type), :subagent_type),
        requests: count(),
        cost: coalesce(sum(cost_sql(e.data)), 0.0)
      }
    )
    |> Repo.all()
    |> Enum.sort_by(
      &{Map.fetch!(%{"main" => 0, "subagent" => 1, "overhead" => 2}, &1.thread), -&1.cost}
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
    bounds = for {_label, from, _to} <- @ages, do: from * 1.0

    rows =
      from(e in requests(filters),
        join: s in subquery(SessionFacts.merged()),
        on: s.session_id == e.session_id,
        group_by: selected_as(:bucket),
        select: %{
          bucket:
            selected_as(
              fragment(
                "width_bucket(extract(epoch from ? - ?)::float8 / 3600, ?::float8[])",
                e.time,
                s.first_at,
                ^bounds
              ),
              :bucket
            ),
          requests: count(),
          priced: count(cost_sql(e.data)),
          cost: sum(cost_sql(e.data)),
          read: sum(fragment("coalesce((?->>'cache_read_tokens')::bigint, 0)", e.data))
        }
      )
      |> Repo.all()
      |> Map.new(&{&1.bucket, &1})

    for {{label, _from, _to}, i} <- Enum.with_index(@ages, 1) do
      b = rows[i] || %{requests: 0, priced: 0, cost: nil, read: 0}

      %{
        label: label,
        requests: b.requests,
        cost: b.cost || 0,
        cost_per_request: if(b.priced > 0, do: b.cost / b.priced),
        context_per_request: if(b.requests > 0, do: to_number(b.read) / b.requests)
      }
    end
  end

  def context_by_tool(filters) do
    hooked =
      from(e in Event, where: e.kind == "tool_size", distinct: true, select: e.session_id)
      |> scope(Map.delete(filters, :person))
      |> person_sessions(filters)

    sizes =
      from(e in Event,
        where:
          e.kind == "tool_size" or
            (e.kind == "tool_result" and not is_nil(fragment("?->>'result_bytes'", e.data)) and
               e.session_id not in subquery(hooked)),
        group_by: fragment("?->>'tool'", e.data),
        select: %{
          tool: fragment("?->>'tool'", e.data),
          calls: count(e.id),
          bytes: sum(fragment("(?->>'result_bytes')::bigint", e.data))
        }
      )
      |> scope(Map.delete(filters, :person))
      |> person_sessions(filters)
      |> Repo.all()
      |> Enum.map(&%{&1 | bytes: to_number(&1.bytes)})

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
    from(e in Event,
      where: e.kind == "tool_result" and fragment("?->>'tool'", e.data) == "Skill",
      group_by: fragment("?->>'skill'", e.data),
      select: %{
        skill: fragment("?->>'skill'", e.data),
        loads: count(e.id),
        sessions: count(e.session_id, :distinct),
        bytes: sum(fragment("coalesce((?->>'result_bytes')::bigint, 0)", e.data))
      }
    )
    |> scope(filters)
    |> Repo.all()
    |> Enum.map(fn s ->
      bytes = to_number(s.bytes)

      Map.merge(s, %{
        bytes: bytes,
        tokens_per_load: div(div(bytes, max(s.loads, 1)), @bytes_per_token)
      })
    end)
    |> Enum.sort_by(&(-&1.bytes))
  end
end
