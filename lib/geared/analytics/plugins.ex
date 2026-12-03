defmodule Geared.Analytics.Plugins do
  @moduledoc """
  The Claude Code plugins: which plugins people have installed, and which
  plugins they use.

  - Installed: the Geared client for Claude Code sends the plugins that
    `enabledPlugins` turns on, as `name@marketplace`, at each session start
    (`session_config`, `Geared.Ingest.Hook.toolset/1`). A person has a
    plugin installed when a session start of the window, at most #{13}
    weeks back from its end, lists it. Only people whose client sends the
    list count, so an older client does not make a plugin look unused. Only
    Claude Code sends the list.
  - Used: the data has no plugin on a skill run or a tool call, so Geared
    links them by name. A skill of a plugin runs as `plugin:skill`
    (`Geared.Analytics.Skills.used/1`), and Claude Code names a tool of an
    MCP server of a plugin `mcp__plugin_<plugin>_<server>__<tool>`, as
    real Claude Code transcripts show. `plugin` is the part of the plugin
    key before `@`. When two plugin names match, the longest name wins.
  - Seen: a plugin has a use in the last weeks, a skill in a skill list
    (scope `plugin`) or an MCP server in a list of MCP servers
    (`Geared.Analytics.Mcp.names/1`). Only
    for these plugins can Geared see a use. A plugin with only commands,
    agents or hooks is never used in the data, so `unused?/1` is false
    for it.
  - Last used: the last hour with a use, from the #{13} weeks before the
    end of the window, or from the start of a longer window.
  """

  alias Geared.{Repo, Rollups}
  alias Geared.Activity.SessionFacts
  alias Geared.Analytics.{Mcp, Query, Skills}

  @weeks 13
  @day 86_400

  @doc """
  One row for each plugin that a list of the window names: `name` (the
  plugin key), `installed` and `used` (people), `seen` (Geared can see a
  use, see the module doc) and `last_used`. `reporting` is the number of
  people whose client sent a plugin list.
  """
  def page(filters) do
    names = names(filters)
    listed = listed_skills(filters)
    installed = installed(filters)
    used = used(filters, names, listed)

    %{
      rows: rows(names, installed, used, seen(filters, names, listed), filters),
      reporting: reporting(installed)
    }
  end

  @doc "Whether people installed the plugin of a row of `page/1` and no person used it, when Geared can see a use."
  def unused?(row), do: row.seen and row.installed > 0 and row.used == 0

  defp reporting(installed), do: installed |> Enum.map(& &1.person) |> people()

  defp rows(names, installed, used, seen, filters) do
    installers = installed |> Enum.filter(& &1.plugin) |> Enum.group_by(& &1.plugin, & &1.person)
    users = Enum.group_by(used, & &1.plugin)
    since = Rollups.floor_hour(filters.since)

    names
    |> Enum.filter(&(Map.has_key?(installers, &1) or Map.has_key?(users, &1)))
    |> Enum.map(fn name ->
      uses = Map.get(users, name, [])

      %{
        name: name,
        installed: installers |> Map.get(name, []) |> people(),
        used: for(u <- uses, DateTime.compare(u.last, since) != :lt, do: u.person) |> people(),
        seen: uses != [] or MapSet.member?(seen, name),
        last_used: uses |> Enum.map(& &1.last) |> Enum.max(DateTime, fn -> nil end)
      }
    end)
    |> Enum.sort_by(&{-&1.used, -&1.installed, &1.name})
  end

  defp people(list), do: list |> Enum.reject(&is_nil/1) |> Enum.uniq() |> length()

  # The plugin lists of the window, at most #{@weeks} weeks back from its
  # end, as the MCP server lists (`Geared.Analytics.Mcp`).
  defp scan(filters) do
    weeks = DateTime.add(filters.until, -@weeks * 7 * @day)
    %{filters | since: Enum.max([filters.since, weeks], DateTime)}
  end

  defp lists_sql do
    """
    SELECT session_id, data->'plugins' AS list FROM events
    WHERE kind = 'session_config' AND agent = 'claude_code' AND data ? 'plugins'
      AND time >= $1 AND time < $2
    """
  end

  # The plugin keys in the lists of all people, for the links by name.
  defp names(filters) do
    %{since: since, until: until} = scan(filters)

    Repo.query!(
      "SELECT DISTINCT p FROM (#{lists_sql()}) c, jsonb_array_elements_text(c.list) p ORDER BY 1",
      [since, until]
    ).rows
    |> Enum.map(&hd/1)
  end

  @doc """
  The installed plugins of the window: one row for each person and plugin
  key of a list. A person whose lists were empty has a row with a nil
  plugin.
  """
  def installed(filters) do
    filters = scan(filters)

    Repo.query!(
      """
      WITH c AS MATERIALIZED (#{lists_sql()}),
      f AS (#{SessionFacts.merged_sql("SELECT session_id FROM c")})
      SELECT DISTINCT coalesce(f.otel_person, f.person), p
      FROM c JOIN f USING (session_id) LEFT JOIN LATERAL jsonb_array_elements_text(c.list) p ON true
      WHERE ($5::text IS NULL OR f.agent = $5)
        AND ($3::text[] IS NULL OR lower(coalesce(f.otel_team, f.team)) = ANY($3))
        AND ($4::text IS NULL OR coalesce(f.otel_person, f.person) = $4)
      """,
      [filters.since, filters.until, Query.team_keys(filters), filters[:person], filters[:agent]]
    ).rows
    |> Enum.map(fn [person, plugin] -> %{person: person, plugin: plugin} end)
  end

  # The uses of the plugins in `names`: one row for each plugin, person and
  # skill run or MCP tool, with the last hour of the use. A slash command
  # counts only when a skill list has its name (`listed`), as for skills,
  # because a command of `.claude/commands/<folder>` is also `folder:name`.
  defp used(_filters, [], _listed), do: []

  defp used(filters, names, listed) do
    weeks = DateTime.add(filters.until, -@weeks * 7 * @day)
    long = %{filters | since: Enum.min([filters.since, weeks], DateTime)}

    skills =
      for %{skill: skill} = r when is_binary(skill) <- Skills.used(long),
          r.via == "tool" or MapSet.member?(listed, skill),
          plugin <- owners(names, skill, &skill_prefix/1),
          do: %{plugin: plugin, person: r.person, last: r.last}

    tools =
      "session_hour_tools"
      |> Rollups.all(long, """
      SELECT tool, person, max(hour) AS last FROM rows
      WHERE tool LIKE 'mcp\\_\\_plugin\\_%' AND #{Mcp.calls_sql()} > 0
      GROUP BY 1, 2
      """)
      |> Enum.flat_map(fn r ->
        with {server, _tool} <- Mcp.parse(r.tool) do
          for plugin <- owners(names, Mcp.server_name(server), &server_prefix/1),
              do: %{plugin: plugin, person: r.person, last: utc(r.last)}
        else
          _ -> []
        end
      end)

    skills ++ tools
  end

  # The plugins in `names` whose prefix `name` starts with, only the
  # longest prefix.
  defp owners(names, name, prefix) do
    matches = for n <- names, p = prefix.(n), String.starts_with?(name, p), do: {n, byte_size(p)}
    longest = matches |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> nil end)
    for {n, size} <- matches, size == longest, do: n
  end

  defp plugin(key), do: key |> String.split("@", parts: 2) |> hd()
  defp skill_prefix(key), do: plugin(key) <> ":"
  defp server_prefix(key), do: "plugin_" <> Mcp.server_name(plugin(key)) <> "_"

  # The names of the plugin skills in the skill lists of the window.
  defp listed_skills(filters) do
    %{since: since, until: until} = scan(filters)

    Repo.query!(
      """
      SELECT DISTINCT s->>'name'
      FROM (SELECT DISTINCT ON (list) skills FROM session_skills WHERE time >= $1 AND time < $2) l,
        jsonb_array_elements(l.skills) s
      WHERE s->>'scope' = 'plugin'
      """,
      [since, until]
    ).rows
    |> MapSet.new(&hd/1)
  end

  # The plugins with a skill in a skill list or an MCP server in a list of
  # MCP servers.
  defp seen(filters, names, listed) do
    skills = for s <- listed, n <- owners(names, s, &skill_prefix/1), do: n
    servers = for s <- Mcp.names(filters), n <- owners(names, s, &server_prefix/1), do: n

    MapSet.new(skills ++ servers)
  end

  defp utc(%NaiveDateTime{} = t), do: DateTime.from_naive!(t, "Etc/UTC")
  defp utc(t), do: t
end
