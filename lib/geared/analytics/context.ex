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
  alias Geared.Activity.{Event, Prices}

  @bytes_per_token 4

  def bytes_per_token, do: @bytes_per_token

  def cost_by_type(filters) do
    requests(filters)
    |> select([e], %{model: fragment("?->>'model'", e.data), data: e.data})
    |> Repo.all()
    |> Enum.reduce(
      %{
        "input" => 0.0,
        "cache_read" => 0.0,
        "cache_write" => 0.0,
        "output" => 0.0,
        "unpriced" => 0.0
      },
      fn r, acc ->
        reported = r.data["cost_usd"]
        parts = Prices.split(r.model, r.data)
        estimate = parts && parts |> Map.values() |> Enum.sum()

        cond do
          parts && estimate > 0 ->
            scale = if is_number(reported), do: reported / estimate, else: 1.0
            Enum.reduce(parts, acc, fn {k, v}, a -> Map.update!(a, k, &(&1 + v * scale)) end)

          is_number(reported) ->
            Map.update!(acc, "unpriced", &(&1 + reported))

          true ->
            acc
        end
      end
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
    starts =
      from(e in Event,
        where: not is_nil(e.session_id) and not is_nil(e.kind),
        group_by: e.session_id,
        select: %{session_id: e.session_id, started: min(e.time)}
      )

    rows =
      from(e in requests(filters),
        join: s in subquery(starts),
        on: s.session_id == e.session_id,
        select: %{
          hours: fragment("extract(epoch from ? - ?) / 3600", e.time, s.started),
          cost: cost_sql(e.data),
          read: fragment("coalesce((?->>'cache_read_tokens')::bigint, 0)", e.data)
        }
      )
      |> Repo.all()
      |> Enum.map(&%{&1 | hours: to_float(&1.hours)})

    for {label, from, to} <- @ages do
      bucket = Enum.filter(rows, &(&1.hours >= from and (is_nil(to) or &1.hours < to)))
      priced = for r <- bucket, r.cost, do: r.cost

      %{
        label: label,
        requests: length(bucket),
        cost: Enum.sum(priced),
        cost_per_request: if(priced != [], do: Enum.sum(priced) / length(priced)),
        context_per_request:
          if(bucket != [], do: Enum.sum_by(bucket, &to_number(&1.read)) / length(bucket))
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

  defp to_float(%Decimal{} = d), do: Decimal.to_float(d)
  defp to_float(nil), do: 0.0
  defp to_float(n), do: n * 1.0
end
