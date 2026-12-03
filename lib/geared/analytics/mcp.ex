defmodule Geared.Analytics.Mcp do
  @moduledoc """
  The tools that the agents call and the MCP servers of the MCP tools,
  from the tool rows of the rollups (`session_hour_tools`).

  - Names: ingest gives every MCP call the name `mcp__<server>__<tool>`
    (`Geared.Ingest.Normalize.tool_name/1`). Without
    OTEL_LOG_TOOL_DETAILS=1, Claude Code sends only the placeholder
    `mcp_tool` for a server that a person added. These calls have no
    server and no tool, and the page counts them as unnamed. Other tools,
    such as Bash, have no server.
  - Calls and failures: the tool results of OpenTelemetry. A hook row has
    sizes and no result, so it adds no call.
  - Used: a session used a tool when it has an OpenTelemetry call or a hook
    size of it. The hooks always send the name `mcp__<server>__<tool>`,
    also without OTEL_LOG_TOOL_DETAILS=1, so a call without the details
    still names its server here.
  - Sessions and people: the main sessions and the people that used the
    tool or server.
  - Installed: the Claude Code client sends the names of the MCP servers of
    the person and the project at each session start (`session_config`,
    `Geared.Ingest.Hook.toolset/1`). A person has a server installed when a
    session start of the window lists it. Only people whose client sends
    the list count, so an older client does not make a server look unused.
    The names become the names of the tool calls (`server_name/1`).
  - Last used: the last hour with a use, from the #{13} weeks before the
    end of the window.
  - Result tokens: the result size that Claude Code sends
    (`tool_result_size_bytes`), divided by
    `Geared.Analytics.Context.bytes_per_token/0`. The result cost is an
    estimate at list prices: the result enters the context once, at the
    cache write price of the model with the most requests of the session.
    Later requests read the result again, and the tool definitions of the
    server are in every request. The data has no size for either, so the
    cost is a lower bound. It is nil when no call has a size.
  - Trend: the calls of each day of the window, or of each week for a
    window longer than #{31} days. A window longer than #{26} weeks has
    buckets of several weeks, so a trend has at most #{31} bars. The first
    bucket starts at the start of the window.
  """

  alias Geared.{Analytics, Repo, Rollups}
  alias Geared.Activity.{Prices, SessionFacts}
  alias Geared.Analytics.{Context, Query}

  @placeholder "mcp_tool"
  @day 86_400
  @daily_days 31
  @max_weeks 26
  @last_weeks 13

  def last_weeks, do: @last_weeks

  @doc """
  The server and tool of a tool name: `{server, tool}` for
  `mcp__<server>__<tool>`, `:unnamed` for the placeholder of Claude Code,
  and nil for a tool that is not an MCP tool. The tool keeps any later
  `__`, because a tool name can have one. A name without a server or a
  tool is not an MCP name.
  """
  def parse(@placeholder), do: :unnamed

  def parse("mcp__" <> rest) do
    case String.split(rest, "__", parts: 2) do
      [server, tool] when server != "" and tool != "" -> {server, tool}
      _ -> nil
    end
  end

  def parse(_tool), do: nil

  @doc """
  The server name of a configured MCP server as the tool names have it:
  letters, digits, `_` and `-` stay, and the other characters become `_`
  (`Geared.Ingest.Normalize.tool_name/1`).
  """
  def server_name(name), do: String.replace(name, ~r/[^A-Za-z0-9_-]/, "_")

  @doc "The trend buckets of the filters: `{days in a bucket, count}`."
  def buckets(%{since: since, until: until}) do
    days = DateTime.diff(until, since) / @day

    size =
      if days <= @daily_days, do: 1, else: 7 * ceil(ceil(days / 7) / @max_weeks)

    {size, max(ceil(days / size), 1)}
  end

  @doc """
  The tool report of the filters: one row for each MCP server
  (`servers`) and each tool (`tools`, MCP tools and other tools), and the
  `unnamed` MCP calls. A tool row has `name`, the tool name of the data,
  `tool`, the name without its server, and `server`, nil for a tool that
  is not an MCP tool. A row has `calls`,
  `failures`, `sessions`, `people`, `sized` (calls with a result size),
  `tokens`, `cost`, `trend` (calls per bucket, oldest first) and
  `last_used`. A server row also has `tools`, its number of tools with a
  use, and `installed`, the people who have it installed. A server that
  people installed and nobody used has a row with 0 calls. `reporting` is
  the number of people whose client sent the list of MCP servers.
  """
  def page(filters) do
    {days, n} = buckets(filters)

    %{stats: stats, trend: trend, cost: cost, last: last, installed: installed} =
      Analytics.concurrently(%{
        stats: fn -> stats(filters) end,
        trend: fn -> trend(filters, days * @day, n) end,
        cost: fn -> cost(filters) end,
        last: fn -> last_used(filters) end,
        installed: fn -> installed(filters) end
      })

    rows = Enum.map(stats, &row(&1, trend, cost, last, n))
    {unnamed, named} = Enum.split_with(rows, &(&1.server == ""))
    {servers, tools} = Enum.split_with(named, &is_nil(&1.tool))
    counts = Enum.frequencies_by(tools, & &1.server)
    installers = installed |> Enum.filter(& &1.server) |> Enum.group_by(& &1.server, & &1.person)
    used = Map.new(servers, &{&1.server, &1})

    %{
      servers:
        (Map.keys(used) ++ Map.keys(installers))
        |> Enum.uniq()
        |> Enum.map(fn server ->
          used
          |> Map.get_lazy(server, fn -> unused(server, last, n) end)
          |> Map.merge(%{
            tools: Map.get(counts, server, 0),
            installed: installers |> Map.get(server, []) |> people()
          })
        end)
        |> Enum.sort_by(&{-&1.calls, -&1.people, -&1.installed, &1.server}),
      tools: Enum.sort_by(tools, &{-&1.calls, &1.name}),
      unnamed: Enum.find(unnamed, &is_nil(&1.tool)) || empty(),
      reporting: installed |> Enum.map(& &1.person) |> people(),
      bucket: days
    }
  end

  defp empty,
    do: %{calls: 0, failures: 0, sessions: 0, people: 0, sized: 0, tokens: nil, cost: nil}

  defp unused(server, last, n) do
    Map.merge(empty(), %{
      server: server,
      tool: nil,
      name: nil,
      trend: List.duplicate(0, n),
      last_used: last[{server, nil}]
    })
  end

  defp people(list), do: list |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()

  @doc "The main sessions that used a tool of `server`."
  def session_ids(filters, server) do
    Rollups.all(
      "session_hour_tools",
      filters,
      """
      SELECT DISTINCT root AS id FROM rows
      WHERE (calls > 0 OR size_calls > 0) AND starts_with(tool, 'mcp__')
        AND split_part(tool, '__', 2) = $9
      """,
      [server]
    )
    |> Enum.map(& &1.id)
  end

  @doc """
  The installed MCP servers of the window: one row for each person and
  server name (`server_name/1`) that a Claude Code session start with a
  list of MCP servers named. A person whose lists were empty has a row
  with a nil server.
  """
  def installed(filters) do
    Repo.query!(
      """
      WITH c AS MATERIALIZED (
        SELECT session_id, data->'mcp_servers' AS list FROM events
        WHERE kind = 'session_config' AND time >= $1 AND time < $2 AND data ? 'mcp_servers'
      ), f AS (#{SessionFacts.merged_sql("SELECT session_id FROM c")})
      SELECT DISTINCT coalesce(f.otel_person, f.person), s->>'name'
      FROM c JOIN f USING (session_id) LEFT JOIN LATERAL jsonb_array_elements(c.list) s ON true
      WHERE f.agent = 'claude_code'
        AND ($3::text[] IS NULL OR lower(coalesce(f.otel_team, f.team)) = ANY($3))
        AND ($4::text IS NULL OR coalesce(f.otel_person, f.person) = $4)
      """,
      [filters.since, filters.until, Query.team_keys(filters), filters[:person]]
    ).rows
    |> Enum.map(fn [person, name] -> %{person: person, server: name && server_name(name)} end)
    |> Enum.uniq()
  end

  # The tool rows of the window, with the server of each MCP tool. `server`
  # is empty for the placeholder and null for a tool that is not an MCP
  # tool. The server rows of the null server are not a server, so `stats/1`
  # drops them.
  @tool_rows """
  , t AS (
    SELECT tool,
      CASE
        WHEN tool = '#{@placeholder}' THEN ''
        WHEN starts_with(tool, 'mcp__') AND split_part(tool, '__', 2) <> '' THEN split_part(tool, '__', 2)
      END AS server,
      root, person, hour, calls, failures, result_calls, result_bytes,
      calls > 0 OR size_calls > 0 AS used
    FROM rows WHERE tool IS NOT NULL
  )
  """

  @doc """
  The names of the installed MCP servers of the window (`installed/1`)
  that no person used in the window, in name order: the servers with 0
  people who used them on the page, as for skills.
  """
  def unused(filters) do
    used =
      "session_hour_tools"
      |> Rollups.all(
        filters,
        @tool_rows <> "SELECT DISTINCT server FROM t WHERE used AND person IS NOT NULL"
      )
      |> MapSet.new(& &1.server)

    for(%{server: s} <- installed(filters), s, s not in used, uniq: true, do: s) |> Enum.sort()
  end

  @doc """
  The MCP servers that each main session (`root`) used in the window, as
  a map from the root to a set of server names.
  """
  def by_root(filters) do
    "session_hour_tools"
    |> Rollups.all(
      filters,
      @tool_rows <>
        "SELECT root, array_agg(DISTINCT server) AS servers FROM t WHERE used AND server <> '' GROUP BY root"
    )
    |> Map.new(&{&1.root, MapSet.new(&1.servers)})
  end

  @doc """
  The MCP servers in the lists of the session starts of each session in
  `ids`, as a map from the session to a set of server names
  (`server_name/1`). A session without a list is not in the map.
  """
  def configured([]), do: %{}

  def configured(ids) do
    Repo.query!(
      """
      SELECT DISTINCT e.session_id, s->>'name' FROM events e
      LEFT JOIN LATERAL jsonb_array_elements(e.data->'mcp_servers') s ON true
      WHERE e.kind = 'session_config' AND e.session_id = ANY($1) AND e.data ? 'mcp_servers'
      """,
      [Enum.uniq(ids)]
    ).rows
    |> Enum.group_by(&hd/1, fn [_, name] -> name && server_name(name) end)
    |> Map.new(fn {id, names} -> {id, names |> Enum.reject(&is_nil/1) |> MapSet.new()} end)
  end

  defp stats(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      @tool_rows <>
        """
        SELECT server, CASE WHEN grouping(tool) = 0 THEN tool END AS tool,
          sum(calls)::bigint AS calls, sum(failures)::bigint AS failures,
          count(DISTINCT root) FILTER (WHERE used) AS sessions,
          count(DISTINCT person) FILTER (WHERE used) AS people,
          sum(result_calls)::bigint AS sized
        FROM t GROUP BY GROUPING SETS ((server, tool), (server))
        HAVING bool_or(used) AND (grouping(tool) = 0 OR server IS NOT NULL)
        """
    )
  end

  # The last hour with a use of each tool and each server, from the
  # #{@last_weeks} weeks before the end of the window, or from the start of
  # a longer window.
  defp last_used(filters) do
    weeks = DateTime.add(filters.until, -@last_weeks * 7 * @day)
    long = %{filters | since: Enum.min([filters.since, weeks], DateTime)}

    Rollups.all(
      "session_hour_tools",
      long,
      @tool_rows <>
        """
        SELECT server, CASE WHEN grouping(tool) = 0 THEN tool END AS tool, max(hour) AS last
        FROM t WHERE used GROUP BY GROUPING SETS ((server, tool), (server))
        """
    )
    |> Map.new(&{{&1.server, &1.tool}, utc(&1.last)})
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(t), do: t

  # Calls per bucket, for each tool and each server. A partial first hour
  # starts before the window, so it belongs to the first bucket.
  defp trend(filters, size, n) do
    Rollups.all(
      "session_hour_tools",
      filters,
      @tool_rows <>
        """
        , b AS (
          SELECT *, least(greatest(floor(extract(epoch FROM hour - $1::timestamp) / $9)::int, 0), $10 - 1) AS bucket
          FROM t
        )
        SELECT server, CASE WHEN grouping(tool) = 0 THEN tool END AS tool, bucket,
          sum(calls)::bigint AS calls
        FROM b GROUP BY GROUPING SETS ((server, tool, bucket), (server, bucket))
        """,
      [size, n]
    )
    |> Enum.group_by(&{&1.server, &1.tool}, &{&1.bucket, &1.calls})
    |> Map.new(fn {key, pairs} -> {key, Map.new(pairs)} end)
  end

  # The result bytes of each tool and server for each model, the model
  # with the most requests of the session.
  defp cost(filters) do
    Rollups.all(
      "session_hour_tools",
      filters,
      @tool_rows <>
        """
        , m AS (
          SELECT DISTINCT ON (root) root, model FROM (
            SELECT root, model, sum(requests) AS n FROM models
            WHERE thread <> 'overhead' AND model IS NOT NULL GROUP BY 1, 2
          ) q ORDER BY root, n DESC, model
        )
        SELECT t.server, CASE WHEN grouping(t.tool) = 0 THEN t.tool END AS tool, m.model,
          sum(t.result_bytes)::bigint AS bytes
        FROM t LEFT JOIN m USING (root) WHERE t.result_calls > 0
        GROUP BY GROUPING SETS ((t.server, t.tool, m.model), (t.server, m.model))
        """,
      [],
      also: [models: "session_hour_models"]
    )
    |> Enum.group_by(&{&1.server, &1.tool}, &{&1.model, &1.bytes})
  end

  defp row(stat, trend, cost, last, n) do
    key = {stat.server, stat.tool}
    by_bucket = Map.get(trend, key, %{})
    parts = Map.get(cost, key, [])
    bytes = Enum.sum_by(parts, &elem(&1, 1))

    %{
      server: stat.server,
      tool: short(stat),
      name: stat.tool,
      calls: stat.calls,
      failures: stat.failures,
      sessions: stat.sessions,
      people: stat.people,
      sized: stat.sized,
      tokens: if(stat.sized > 0, do: div(bytes, Context.bytes_per_token())),
      cost: if(stat.sized > 0, do: price(parts)),
      trend: for(b <- 0..(n - 1), do: Map.get(by_bucket, b, 0)),
      last_used: last[key]
    }
  end

  # The tool name without its MCP server.
  defp short(%{server: server, tool: tool}) when server in [nil, ""], do: tool
  defp short(%{tool: nil}), do: nil
  defp short(%{tool: tool}), do: tool |> parse() |> elem(1)

  # The cache write price of the result tokens. Nil when no model of the
  # sized calls has a price, so an unpriced cost is never $0.
  defp price(parts) do
    priced =
      for {model, bytes} <- parts,
          split =
            Prices.split(model, %{"cache_creation_tokens" => bytes / Context.bytes_per_token()}),
          do: split |> Map.values() |> Enum.sum()

    if priced != [], do: Enum.sum(priced)
  end
end
