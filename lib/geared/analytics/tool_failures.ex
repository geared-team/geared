defmodule Geared.Analytics.ToolFailures do
  @moduledoc """
  The failed tool calls of a tool, or of the tools of an MCP server,
  grouped by a normalized error kind.

  - The kind comes only from `error_type`, the error category that the
    agent sends with a failed tool result (for example `ShellError` or
    `Error:ENOENT`). Geared never stores the error message.
    `error_kind/1` normalizes it, so the spellings of one category form
    one kind.
  - The failures come from the raw tool results, with the team, person,
    agent and main session of the session facts, as the tool rows of the
    rollups (`Geared.Rollups`, `session_hour_tools`). So the kinds of a
    tool add up to its failure count on the other pages
    (`Geared.Analytics.tool_results/1`).
  - The rollups keep the failures after the raw rows expire
    (`Geared.Retention`), without their kind. The difference is the kind
    `#{"Not recorded"}`, so the kinds always add up to the count.
  """

  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.{Mcp, Query}
  alias Geared.{Repo, Rollups}

  @none "No error type"
  @not_recorded "Not recorded"
  @generic ~w(error exception err failure)

  def not_recorded, do: @not_recorded

  @doc "False for the kinds that only say that the type is unknown."
  def named?(kind), do: kind not in [@none, @not_recorded]

  @doc """
  The kind of an `error_type`. The same category in other spellings has
  one kind:

  - Parts of a value split at `:`. A generic part such as `Error` drops,
    and the first part left is the category: `Error:ENOENT` is `ENOENT`.
  - The words of CamelCase, `snake_case`, `kebab-case` and spaces. A word
    with a digit is a variable part (an ID or a number) and drops, except
    an error code in capitals such as `E2BIG`. A generic last word such as
    `Error` drops too: `ShellError` and `shell_error` are `Shell`.
  - A code in capitals keeps its case. Other words are in lower case, with
    a capital first letter.

  A value with only generic words keeps them: `Error` is `Error`. A
  missing value, or a value with no word, is `#{@none}`.
  """
  def error_kind(error_type) when is_binary(error_type) do
    parts = error_type |> String.split(":") |> Enum.map(&words/1)

    words =
      Enum.find_value(parts, fn ws -> if specific(ws) != [], do: specific(ws) end) ||
        Enum.find(parts, [], &(&1 != []))

    case words do
      [] -> @none
      [first | rest] -> Enum.join([capitalize(first) | rest], " ")
    end
  end

  def error_kind(_error_type), do: @none

  # The words of one part, without variable words.
  defp words(part) do
    part
    |> String.replace(~r/([a-z])([A-Z])/, "\\1 \\2")
    |> String.replace(~r/([A-Z]+)([A-Z][a-z])/, "\\1 \\2")
    |> String.split(~r/[^A-Za-z0-9]+/, trim: true)
    |> Enum.reject(&(String.match?(&1, ~r/\d/) and not code?(&1)))
    |> Enum.map(&if(code?(&1), do: &1, else: String.downcase(&1)))
  end

  # The words without a generic last word, such as `error`.
  defp specific(words) do
    words
    |> Enum.reverse()
    |> Enum.drop_while(&(String.downcase(&1) in @generic))
    |> Enum.reverse()
  end

  # An error code in capitals, such as ENOENT or E2BIG.
  defp code?(word), do: String.match?(word, ~r/^[A-Z][A-Z0-9]+$/)

  defp capitalize(word), do: if(code?(word), do: word, else: String.capitalize(word))

  @doc """
  The failures of the filters for `scope`, one row for each kind:
  `kind`, `failures`, `sessions` and `people`, the most failures first.
  `scope` is `[tool: name]`, `[mcp_server: server]` or `[]` for all tools.
  `total` is the failure count of the rollups, which the kinds add up to.
  """
  def kinds(filters, scope) do
    rows = failures(filters, scope)
    total = rollup_failures(filters, scope)
    recorded = Enum.sum_by(rows, & &1.failures)

    kinds =
      rows
      |> Enum.group_by(&error_kind(&1.error_type))
      |> Enum.map(fn {kind, rs} ->
        %{
          kind: kind,
          failures: Enum.sum_by(rs, & &1.failures),
          sessions: rs |> Enum.map(& &1.root) |> Enum.uniq() |> length(),
          people: rs |> Enum.map(& &1.person) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()
        }
      end)
      |> Enum.sort_by(&{-&1.failures, &1.kind})

    rest =
      if total > recorded,
        do: [%{kind: @not_recorded, failures: total - recorded, sessions: nil, people: nil}],
        else: []

    %{rows: kinds ++ rest, total: max(total, recorded)}
  end

  @doc "The main sessions with a failure of `kind` in `scope`, as in `kinds/2`."
  def session_ids(filters, scope, kind) do
    for r <- failures(filters, scope), error_kind(r.error_type) == kind, uniq: true, do: r.root
  end

  # One row for each main session, person and error type.
  defp failures(filters, scope) do
    {tool, server} = {scope[:tool], server(scope)}
    teams = Query.team_keys(filters)

    Repo.query!(
      """
      WITH e AS MATERIALIZED (
        SELECT session_id, data->>'error_type' AS error_type FROM events
        WHERE kind = 'tool_result' AND time >= $1 AND time < $2
          AND (data->>'success')::boolean = false AND session_id IS NOT NULL
          AND ($3::text IS NULL OR #{Mcp.tool_sql("data->>'tool'", 8)} = #{Mcp.tool_sql("$3::text", 8)})
          AND ($4::text IS NULL OR #{Mcp.server_sql("data->>'tool'", 8)} = $4)
      ), f AS (#{SessionFacts.merged_sql("SELECT DISTINCT session_id FROM e")})
      SELECT coalesce(f.root, e.session_id), coalesce(f.otel_person, f.person), e.error_type, count(*)
      FROM e LEFT JOIN f USING (session_id)
      WHERE ($5::text[] IS NULL OR lower(coalesce(f.otel_team, f.team)) = ANY($5))
        AND ($6::text IS NULL OR coalesce(f.otel_person, f.person) = $6)
        AND ($7::text IS NULL OR f.agent = $7)
      GROUP BY 1, 2, 3
      """,
      [filters.since, filters.until, tool, server, teams, filters[:person], filters[:agent]] ++
        [(tool || server) && Mcp.names(filters)]
    ).rows
    |> Enum.map(fn [root, person, error_type, n] ->
      %{root: root, person: person, error_type: error_type, failures: n}
    end)
  end

  # The server of the scope goes through `Mcp.server_name/1`, so a link
  # with `-` finds the server too.
  defp server(scope), do: scope[:mcp_server] && Mcp.server_name(scope[:mcp_server])

  defp rollup_failures(filters, scope) do
    server = server(scope)

    [%{n: n}] =
      Rollups.all(
        "session_hour_tools",
        filters,
        """
        SELECT coalesce(sum(failures), 0)::bigint AS n FROM rows
        WHERE ($9::text IS NULL OR #{Mcp.tool_sql("tool", 11)} = #{Mcp.tool_sql("$9::text", 11)})
          AND ($10::text IS NULL OR #{Mcp.server_sql("tool", 11)} = $10)
        """,
        [scope[:tool], server, (scope[:tool] || server) && Mcp.names(filters)]
      )

    n
  end
end
