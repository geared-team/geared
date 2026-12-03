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
  - Connection failures: Claude Code logs `mcp_server_connection` when a
    server connects, disconnects or fails to connect. A row with the
    status `failed` is a failed connection (`connection_failures/1`).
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
  The server name that Geared compares: letters, digits and `_` stay, and
  the other characters become `_`. Claude Code keeps `-` in the server
  part of a tool name and Codex changes it to `_`, so `my-notes` and
  `my_notes` are one server. The tool names keep their characters, and
  `server_sql/2` compares them with `-` as `_`.
  """
  def server_name(name), do: String.replace(name, ~r/[^A-Za-z0-9_]/, "_")

  @doc """
  SQL for the MCP server of the tool name in `column`, with the server
  names of the lists (`names/1`) in parameter `n`. The tool name is
  compared with `-` as `_`, as `server_name/1`. A server name can hold
  `__` after `server_name/1` ("Linear (prod)" is `Linear__prod_`), so the
  longest listed name that the tool name starts with (`mcp__<name>__`) is
  the server. Without one, the server is the part before the next `__`.
  A name needs a tool part after the server, as `parse/1`. The server is
  empty for the placeholder of Claude Code and null for a tool that is not
  an MCP tool. Every reader of this module and
  `Geared.Analytics.ToolFailures` takes the server from here.
  """
  def server_sql(column, n) do
    tool = "replace(#{column}, '-', '_')"

    """
    CASE
      WHEN #{column} = '#{@placeholder}' THEN ''
      WHEN starts_with(#{column}, 'mcp__') THEN coalesce(
        (SELECT k FROM unnest($#{n}::text[]) k
          WHERE starts_with(#{tool}, 'mcp__' || k || '__') AND length(#{tool}) > length(k) + 7
          ORDER BY length(k) DESC LIMIT 1),
        CASE WHEN split_part(#{tool}, '__', 3) <> '' THEN nullif(split_part(#{tool}, '__', 2), '') END)
    END
    """
  end

  # The tool name in `column` with its server part as `server`
  # (`server_sql/2`), which has the characters of its part of the name
  # with `-` as `_`.
  defp canonical_sql(column, server) do
    "CASE WHEN coalesce(#{server}, '') = '' THEN #{column} " <>
      "ELSE 'mcp__' || #{server} || substr(#{column}, length(#{server}) + 6) END"
  end

  @doc """
  SQL for the calls of a row of `session_hour_tools`: the larger of the
  OpenTelemetry calls and the hook calls (`size_calls` and `exec_calls`).
  Codex sends no MCP tool name in OpenTelemetry, so its hook calls are
  its calls. Claude Code sends one hook row for each call, so the two
  counts of a call do not add up. A row with calls is a use.
  """
  def calls_sql, do: "greatest(calls, size_calls + exec_calls)"

  @doc """
  The server names (`server_name/1`) in the lists of MCP servers
  (`lists_sql/1`) of all people in the window, at most #{13} weeks back
  from its end (`scan/1`), for `server_sql/2`.
  """
  def names(filters) do
    %{since: since, until: until} = scan(filters)

    Repo.query!(
      """
      SELECT DISTINCT s->>'name' FROM (#{lists_sql("time >= $1 AND time < $2")}) c,
        jsonb_array_elements(c.list) s
      """,
      [since, until]
    ).rows
    |> Enum.map(fn [name] -> server_name(name) end)
    |> Enum.uniq()
  end

  # The lists of MCP servers, one row for each session and list: the
  # session starts of Claude Code (`session_config`) and the context sizes
  # of Claude Code and Codex (`session_contexts`). The context sizes name
  # each server that the agent lists to the model, also a server of a
  # plugin, and Codex has no list at the session start.
  # `where` filters both on `session_id` and `time`.
  defp lists_sql(where) do
    """
    SELECT session_id, data->'mcp_servers' AS list FROM events
    WHERE kind = 'session_config' AND agent = 'claude_code' AND data ? 'mcp_servers' AND #{where}
    UNION ALL
    SELECT session_id, mcp_servers FROM session_contexts WHERE #{where}
    """
  end

  # The lists of MCP servers are read from at most #{@last_weeks} weeks
  # before the end of the window, as the skill lists (`Geared.Analytics.Skills`).
  defp scan(filters) do
    weeks = DateTime.add(filters.until, -@last_weeks * 7 * @day)
    %{filters | since: Enum.max([filters.since, weeks], DateTime)}
  end

  @doc """
  Whether people installed the server of a server row of `page/1` and no
  person used it, the rule of the skills.
  """
  def unused?(row), do: row.installed > 0 and row.people == 0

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
  use, `installed`, the people who have it installed, and
  `context_cost`, its cost in the context (`context/1`), nil when it is not
  known. A server that people installed and nobody used, or that is only
  in the context sizes, has a row with 0 calls. A server row also has
  `connect_failures` and `connect_people`, its failed connections in the
  window and their people (`connection_failures/1`), and a server that
  only failed to connect has a row too. `unnamed_connect_failures` counts
  the failed connections without a server name. `reporting` is the number
  of people whose client sent the list of MCP servers, and
  `context_sessions` the number of sessions that sent context sizes.
  """
  def page(filters) do
    {days, n} = buckets(filters)
    names = names(filters)

    %{
      stats: stats,
      trend: trend,
      cost: cost,
      last: last,
      installed: installed,
      context: context,
      connections: connections
    } =
      Analytics.concurrently(%{
        stats: fn -> stats(filters, names) end,
        trend: fn -> trend(filters, names, days * @day, n) end,
        cost: fn -> cost(filters, names) end,
        last: fn -> last_used(filters, names) end,
        installed: fn -> installed(filters) end,
        context: fn -> context(filters) end,
        connections: fn -> connection_failures(filters) end
      })

    rows = Enum.map(stats, &row(&1, trend, cost, last, n))
    {unnamed, named} = Enum.split_with(rows, &(&1.server == ""))
    {servers, tools} = Enum.split_with(named, &is_nil(&1.tool))
    counts = Enum.frequencies_by(tools, & &1.server)
    installers = installed |> Enum.filter(& &1.server) |> Enum.group_by(& &1.server, & &1.person)
    used = Map.new(servers, &{&1.server, &1})
    {unnamed_connections, connections} = Map.pop(connections, nil, %{failures: 0})

    %{
      servers:
        (Map.keys(used) ++
           Map.keys(installers) ++ Map.keys(context.cost) ++ Map.keys(connections))
        |> Enum.uniq()
        |> Enum.map(fn server ->
          used
          |> Map.get_lazy(server, fn -> unused(server, last, n) end)
          |> Map.merge(%{
            tools: Map.get(counts, server, 0),
            installed: installers |> Map.get(server, []) |> people(),
            context_cost: context.cost[server],
            connect_failures: get_in(connections, [server, :failures]) || 0,
            connect_people: get_in(connections, [server, :people]) || 0
          })
        end)
        |> Enum.sort_by(&{-&1.calls, -&1.people, -&1.installed, -&1.connect_failures, &1.server}),
      tools: Enum.sort_by(tools, &{-&1.calls, &1.name}),
      unnamed: Enum.find(unnamed, &is_nil(&1.tool)) || empty(),
      unnamed_connect_failures: unnamed_connections.failures,
      reporting: installed |> Enum.map(& &1.person) |> people(),
      context_sessions: context.sessions,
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

  @doc """
  The context cost of each MCP server in the window, from the context
  sizes of the sessions (`session_contexts`, the latest send of each
  session), as a map `cost` from the server name (`server_name/1`) to
  USD. For each session with requests in the window, `listed_bytes` and
  `loaded_bytes` of the server count in each request that is not an
  overhead request, at the cache read price of the model of the request.
  The listed tools are in every request. The context sizes do not say in
  which request a loaded definition enters, so the loaded bytes count in
  every request too, and the cost is an upper bound. A cost is nil when no
  model of its sessions has a price. `sessions` is the number of sessions
  with requests in the window that sent context sizes.
  """
  def context(filters) do
    rows =
      Rollups.all(
        "session_hour_models",
        filters,
        """
        , r AS (
          SELECT session_id, model, sum(requests) AS requests FROM rows
          WHERE thread <> 'overhead' AND session_id IN (SELECT session_id FROM session_contexts)
          GROUP BY 1, 2
        ), q AS (
          SELECT c.mcp_servers, r.model, sum(r.requests) AS requests
          FROM r JOIN session_contexts c USING (session_id) GROUP BY 1, 2
        )
        SELECT s->>'name' AS name, q.model,
          sum(q.requests * ((s->>'listed_bytes')::bigint + (s->>'loaded_bytes')::bigint))::bigint AS bytes
        FROM q CROSS JOIN LATERAL jsonb_array_elements(q.mcp_servers) s
        GROUP BY 1, 2
        UNION ALL
        SELECT NULL, NULL, count(DISTINCT session_id) FROM r
        """
      )

    {[%{bytes: sessions}], servers} = Enum.split_with(rows, &is_nil(&1.name))

    cost =
      servers
      |> Enum.group_by(&server_name(&1.name), &{&1.model, &1.bytes})
      |> Map.new(fn {server, parts} -> {server, price(parts, "cache_read_tokens")} end)

    %{cost: cost, sessions: sessions}
  end

  @doc """
  The main sessions that used a tool of `server`. The server goes through
  `server_name/1`, so a link with `-` finds the server too.
  """
  def session_ids(filters, server) do
    Rollups.all(
      "session_hour_tools",
      filters,
      "SELECT DISTINCT root AS id FROM rows WHERE #{calls_sql()} > 0 AND #{same_server_sql("tool", 9, 10)}",
      [server_name(server), names(filters)]
    )
    |> Enum.map(& &1.id)
  end

  @doc """
  The installed MCP servers of the window, at most #{13} weeks back from
  its end: one row for each person and server name (`server_name/1`) that
  a list of MCP servers named (`lists_sql/1`): a Claude Code session
  start, or the context sizes of a Claude Code or Codex session. A person whose lists
  were empty has a row with a nil server. Only Claude Code and Codex send
  the lists, so an agent filter of another agent gives no row.
  """
  def installed(filters) do
    filters = scan(filters)

    Repo.query!(
      """
      WITH c AS MATERIALIZED (#{lists_sql("time >= $1 AND time < $2")}),
      f AS (#{SessionFacts.merged_sql("SELECT session_id FROM c")})
      SELECT DISTINCT coalesce(f.otel_person, f.person), s->>'name'
      FROM c JOIN f USING (session_id) LEFT JOIN LATERAL jsonb_array_elements(c.list) s ON true
      WHERE ($5::text IS NULL OR f.agent = $5)
        AND ($3::text[] IS NULL OR lower(coalesce(f.otel_team, f.team)) = ANY($3))
        AND ($4::text IS NULL OR coalesce(f.otel_person, f.person) = $4)
      """,
      [filters.since, filters.until, Query.team_keys(filters), filters[:person], filters[:agent]]
    ).rows
    |> Enum.map(fn [person, name] -> %{person: person, server: name && server_name(name)} end)
    |> Enum.uniq()
  end

  @doc """
  The failed connections of each MCP server in the window, from the
  `mcp_connection` rows of Claude Code (`status` is `failed`), as a map
  from the server name (`server_name/1`, in SQL) to `%{failures, people}`. Claude
  Code names the server only with OTEL_LOG_TOOL_DETAILS=1, so the failures
  without a name have the key nil. `people` counts the people of the
  sessions. Claude Code can log a failure before the person signs in, and
  such a row has no person.
  """
  def connection_failures(filters) do
    Repo.query!(
      """
      WITH c AS MATERIALIZED (
        SELECT session_id, regexp_replace(data->>'server', '[^A-Za-z0-9_]', '_', 'g') AS server FROM events
        WHERE kind = 'mcp_connection' AND data->>'status' = 'failed'
          AND time >= $1 AND time < $2 AND session_id IS NOT NULL
      ), f AS (#{SessionFacts.merged_sql("SELECT session_id FROM c")})
      SELECT c.server, count(*), count(DISTINCT coalesce(f.otel_person, f.person))
      FROM c JOIN f USING (session_id)
      WHERE ($5::text IS NULL OR f.agent = $5)
        AND ($3::text[] IS NULL OR lower(coalesce(f.otel_team, f.team)) = ANY($3))
        AND ($4::text IS NULL OR coalesce(f.otel_person, f.person) = $4)
      GROUP BY 1
      """,
      [filters.since, filters.until, Query.team_keys(filters), filters[:person], filters[:agent]]
    ).rows
    |> Map.new(fn [server, failures, people] ->
      {server, %{failures: failures, people: people}}
    end)
  end

  # SQL for `t`, the tool rows of the window for the reader that follows:
  # one row for each tool name and each value of the columns `keys` of
  # `rows`, with the server of the tool, the calls of `calls_sql/0`,
  # `failures`, `result_calls`, `result_bytes` and `used` (a call). The
  # tool name has the server of `server_sql/2` (the names in parameter `n`)
  # as its server part, so `mcp__chrome-devtools__click` of Claude Code
  # and `mcp__chrome_devtools__click` of Codex are one tool. The rows add
  # up for each raw tool name first, so the matcher runs once for each raw
  # name, not for each row. The server rows of the null server are not a
  # server, so `stats/2` drops them.
  defp tool_rows(n, keys) do
    k = Enum.map_join(keys, &", #{&1}")

    """
    , a AS (
      SELECT tool AS raw#{k}, sum(#{calls_sql()}) AS calls, sum(failures) AS failures,
        sum(result_calls) AS result_calls, sum(result_bytes) AS result_bytes,
        bool_or(#{calls_sql()} > 0) AS used
      FROM rows WHERE tool IS NOT NULL GROUP BY raw#{k}
    ), n AS (
      SELECT raw, server, #{canonical_sql("raw", "server")} AS tool
      FROM (SELECT raw, #{server_sql("raw", n)} AS server FROM (SELECT DISTINCT raw FROM a) d) s
    ), t AS (SELECT n.tool, n.server, a.* FROM a JOIN n USING (raw))
    """
  end

  @doc """
  SQL that is true when the tool in `column` has the same tool name as
  the tool in parameter `p`, with the server part of each name from
  `server_sql/2` (the names in parameter `n`), as the tool rows of
  `page/1`. Two names are the same when they are equal with `-` as
  `_`, start with the same 5 characters, and are equal after the server
  part. The matcher runs once, for `p`, so each row needs only text
  compares. The equal name comes first, so the planner sees its count.
  """
  def same_tool_sql(column, p, n) do
    tail = "(SELECT coalesce(length(nullif(#{server_sql("$#{p}::text", n)}, '')) + 6, 1))"

    "(#{column} = $#{p}::text OR (octet_length(#{column}) = octet_length($#{p}::text) " <>
      "AND replace(#{column}, '-', '_') = replace($#{p}::text, '-', '_') " <>
      "AND left(#{column}, 5) = left($#{p}::text, 5) AND substr(#{column}, #{tail}) = substr($#{p}::text, #{tail})))"
  end

  @doc """
  SQL that is true when the tool in `column` belongs to the server in
  parameter `p` (`server_sql/2`, the names in parameter `n`). A cheap
  `LIKE` on the name (`mcp__<server>__`, with each `-` and `_` as any one
  character) comes first, so the matcher runs only for these rows.
  """
  def same_server_sql(column, p, n) do
    pattern = "translate(replace(replace($#{p}::text, '\\', '\\\\'), '%', '\\%'), '-', '_')"
    "(#{column} LIKE 'mcp__' || #{pattern} || '__%' AND #{server_sql(column, n)} = $#{p}::text)"
  end

  @doc """
  The names of the installed MCP servers of the window (`installed/1`)
  that no person used in the window, in name order: the rule of
  `unused?/1`, so only people count on both sides.
  """
  def unused(filters) do
    installed = installed(filters)

    used =
      "session_hour_tools"
      |> Rollups.all(
        filters,
        tool_rows(9, ["person"]) <>
          "SELECT DISTINCT server FROM t WHERE used AND person IS NOT NULL",
        [names(filters)]
      )
      |> MapSet.new(& &1.server)

    for(%{server: s, person: p} <- installed, s, p, s not in used, uniq: true, do: s)
    |> Enum.sort()
  end

  @doc """
  The MCP servers that each main session (`root`) used in the window, as
  a map from the root to a set of server names.
  """
  def by_root(filters) do
    "session_hour_tools"
    |> Rollups.all(
      filters,
      tool_rows(9, ["root"]) <>
        "SELECT root, array_agg(DISTINCT server) AS servers FROM t WHERE used AND server <> '' GROUP BY root",
      [names(filters)]
    )
    |> Map.new(&{&1.root, MapSet.new(&1.servers)})
  end

  @doc """
  The MCP servers in the lists (`lists_sql/1`) of each session in `ids`,
  as a map from the session to a set of server names (`server_name/1`). A
  session without a list is not in the map.
  """
  def configured([]), do: %{}

  def configured(ids) do
    Repo.query!(
      """
      SELECT DISTINCT c.session_id, s->>'name' FROM (#{lists_sql("session_id = ANY($1)")}) c
      LEFT JOIN LATERAL jsonb_array_elements(c.list) s ON true
      """,
      [Enum.uniq(ids)]
    ).rows
    |> Enum.group_by(&hd/1, fn [_, name] -> name && server_name(name) end)
    |> Map.new(fn {id, names} -> {id, names |> Enum.reject(&is_nil/1) |> MapSet.new()} end)
  end

  defp stats(filters, names) do
    Rollups.all(
      "session_hour_tools",
      filters,
      tool_rows(9, ["root", "person"]) <>
        """
        SELECT server, CASE WHEN grouping(tool) = 0 THEN tool END AS tool,
          sum(calls)::bigint AS calls, sum(failures)::bigint AS failures,
          count(DISTINCT root) FILTER (WHERE used) AS sessions,
          count(DISTINCT person) FILTER (WHERE used) AS people,
          sum(result_calls)::bigint AS sized
        FROM t GROUP BY GROUPING SETS ((server, tool), (server))
        HAVING bool_or(used) AND (grouping(tool) = 0 OR server IS NOT NULL)
        """,
      [names]
    )
  end

  # The last hour with a use of each tool and each server, from the
  # #{@last_weeks} weeks before the end of the window, or from the start of
  # a longer window.
  defp last_used(filters, names) do
    weeks = DateTime.add(filters.until, -@last_weeks * 7 * @day)
    long = %{filters | since: Enum.min([filters.since, weeks], DateTime)}

    Rollups.all(
      "session_hour_tools",
      long,
      tool_rows(9, ["hour"]) <>
        """
        SELECT server, CASE WHEN grouping(tool) = 0 THEN tool END AS tool, max(hour) AS last
        FROM t WHERE used GROUP BY GROUPING SETS ((server, tool), (server))
        """,
      [names]
    )
    |> Map.new(&{{&1.server, &1.tool}, utc(&1.last)})
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(t), do: t

  # Calls per bucket, for each tool and each server. A partial first hour
  # starts before the window, so it belongs to the first bucket.
  defp trend(filters, names, size, n) do
    Rollups.all(
      "session_hour_tools",
      filters,
      tool_rows(11, ["hour"]) <>
        """
        , b AS (
          SELECT *, least(greatest(floor(extract(epoch FROM hour - $1::timestamp) / $9)::int, 0), $10 - 1) AS bucket
          FROM t
        )
        SELECT server, CASE WHEN grouping(tool) = 0 THEN tool END AS tool, bucket,
          sum(calls)::bigint AS calls
        FROM b GROUP BY GROUPING SETS ((server, tool, bucket), (server, bucket))
        """,
      [size, n, names]
    )
    |> Enum.group_by(&{&1.server, &1.tool}, &{&1.bucket, &1.calls})
    |> Map.new(fn {key, pairs} -> {key, Map.new(pairs)} end)
  end

  # The result bytes of each tool and server for each model, the model
  # with the most requests of the session.
  defp cost(filters, names) do
    Rollups.all(
      "session_hour_tools",
      filters,
      tool_rows(9, ["root"]) <>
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
      [names],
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
      cost: if(stat.sized > 0, do: price(parts, "cache_creation_tokens")),
      trend: for(b <- 0..(n - 1), do: Map.get(by_bucket, b, 0)),
      last_used: last[key]
    }
  end

  # The tool name without its MCP server. The server has the bytes of its
  # part of the tool name, with `-` as `_` (`server_sql/2`).
  defp short(%{server: server, tool: tool}) when server in [nil, ""], do: tool
  defp short(%{tool: nil}), do: nil

  defp short(%{server: server, tool: tool}) do
    n = byte_size("mcp__#{server}__")
    binary_part(tool, n, byte_size(tool) - n)
  end

  # The price of the tokens of `bytes` for each model, as `kind` tokens.
  # Nil when no model has a price, so an unpriced cost is never $0.
  defp price(parts, kind) do
    priced =
      for {model, bytes} <- parts,
          split = Prices.split(model, %{kind => bytes / Context.bytes_per_token()}),
          do: split |> Map.values() |> Enum.sum()

    if priced != [], do: Enum.sum(priced)
  end
end
