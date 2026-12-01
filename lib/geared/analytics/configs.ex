defmodule Geared.Analytics.Configs do
  @moduledoc """
  Compares sessions by configuration. The hook sends a fingerprint of the
  configuration files at the start of each session (hashes of CLAUDE.md
  and AGENTS.md, a hash of the skill names, and from Claude Code hashes of
  the MCP server and plugin names, `Geared.Ingest.Hook`). Sessions with the
  same fingerprint form a group. The list shows what each configuration
  holds and what changed from the previous configuration of a person, so
  a reader does not need the hash.

  An admin can name a set of fingerprints (`Geared.Analytics.Configs.Group`),
  for example "with the security MCP". The practices page compares the
  sessions of a group with the other sessions with a fingerprint
  (`Geared.Analytics.SessionDrivers.config_group/1`), with the gate and
  the interval of the practices.
  """

  import Ecto.Query
  import Geared.Analytics.Query
  alias Geared.Repo
  alias Geared.Activity.{Event, SessionFacts}
  alias Geared.Analytics.Configs.Group
  alias Geared.Outcomes.PullRequest

  @lookback_weeks 13

  # The parts that hold the hash of a list, not of a file.
  @list_parts ["skills", "MCP servers", "plugins"]

  @doc """
  One row for each fingerprint of the filters, the newest first, with
  `fingerprint`, `parts`, `first_seen`, the numbers of its sessions and:

  - `contents`: what the configuration holds (`contents/2`), from its
    newest session in the window.
  - `people`: the number of people with a session of the configuration.
  - `repos`: the repositories where its sessions started, the most
    sessions first (`Geared.Ingest.Hook`).
  - `change`: what changed from the previous configuration of the person
    who used it first (`change/2`), as `%{person, items}`. `items` is
    empty when the earlier session sent no list to compare. `change` is
    nil when that person has no earlier configuration in the
    #{@lookback_weeks} weeks before the end of the window, or when the
    sessions have no person.
  """
  def configs(filters) do
    rows = rows(filters)
    ids = rows |> Enum.map(& &1.session_id) |> Enum.uniq()
    data = %{costs: session_costs(ids), merged: merged_by_session(ids)}
    by_fingerprint = Enum.group_by(rows, & &1.fingerprint)
    sessions = Map.new(by_fingerprint, fn {fp, rs} -> {fp, Enum.map(rs, & &1.session_id)} end)
    people = people(ids)
    switches = switches(filters, people |> Map.values() |> Enum.uniq())

    newest =
      Map.new(by_fingerprint, fn {fp, rs} -> {fp, Enum.max_by(rs, & &1.time, DateTime)} end)

    snapshots =
      snapshots(Enum.map(newest, fn {_fp, r} -> r.session_id end) ++ previous_ids(switches))

    by_fingerprint
    |> Enum.map(fn {fp, rs} ->
      first_seen = rs |> Enum.map(& &1.time) |> Enum.min(DateTime)
      own = snapshots[{newest[fp].session_id, fp}] || %{parts: hd(rs).parts}

      Map.merge(
        %{
          fingerprint: fp,
          parts: hd(rs).parts,
          first_seen: first_seen,
          contents: contents(own, newest[fp]),
          people:
            rs |> Enum.map(&people[&1.session_id]) |> Enum.reject(&is_nil/1) |> uniq_count(),
          repos:
            rs
            |> Enum.uniq_by(& &1.session_id)
            |> Enum.map(& &1.repo)
            |> Enum.reject(&is_nil/1)
            |> Enum.frequencies()
            |> Enum.sort_by(fn {repo, n} -> {-n, repo} end)
            |> Enum.map(&elem(&1, 0)),
          change:
            with %{previous: {id, prev_fp}, person: person} <- switches[fp],
                 %{} = prev <- snapshots[{id, prev_fp}] do
              %{person: person, items: change(prev, own)}
            else
              _ -> nil
            end
        },
        numbers(sessions[fp], data)
      )
    end)
    |> Enum.sort_by(& &1.first_seen, {:desc, DateTime})
  end

  defp uniq_count(list), do: list |> Enum.uniq() |> length()

  @doc """
  What a configuration holds, from a snapshot of `snapshots/1` and its
  newest row: `files` (the configuration files with a hash, sorted),
  `skills`, `mcp_servers` and `plugins` (sorted names, nil when the client
  sent no list) and `rules` (`%{"allow", "deny"}`, or nil). The rule
  counts are not part of the fingerprint, so they come from the newest
  session.
  """
  def contents(snapshot, newest) do
    %{
      files: snapshot.parts |> Map.keys() |> Enum.reject(&(&1 in @list_parts)) |> Enum.sort(),
      skills: snapshot[:skills],
      mcp_servers: snapshot[:mcp_servers],
      plugins: snapshot[:plugins],
      rules: newest[:rules]
    }
  end

  @doc """
  What changed from the snapshot `prev` to the snapshot `curr`, as short
  lines: a configuration file "added", "removed" or "changed" (its hash),
  and a skill, an MCP server or a plugin "added" or "removed". A list
  compares only when both snapshots have it, because an older client sent
  no list, so a missing list never shows as "added".
  """
  def change(prev, curr) do
    files =
      (Map.keys(prev.parts) ++ Map.keys(curr.parts))
      |> Enum.uniq()
      |> Enum.reject(&(&1 in @list_parts))
      |> Enum.sort()
      |> Enum.flat_map(fn file ->
        case {prev.parts[file], curr.parts[file]} do
          {same, same} -> []
          {nil, _} -> ["#{file} added"]
          {_, nil} -> ["#{file} removed"]
          _ -> ["#{file} changed"]
        end
      end)

    lists =
      for {key, label} <- [skills: "skill", mcp_servers: "MCP server", plugins: "plugin"],
          is_list(prev[key]) and is_list(curr[key]),
          {name, verb} <-
            Enum.map(curr[key] -- prev[key], &{&1, "added"}) ++
              Enum.map(prev[key] -- curr[key], &{&1, "removed"}),
          do: "#{label} #{name} #{verb}"

    files ++ lists
  end

  # The person of each session, in lower case, as in `Geared.Rollups`: the
  # OpenTelemetry person, else the hook person.
  defp people(ids) do
    from(f in SessionFacts,
      where: f.session_id in ^ids,
      group_by: f.session_id,
      select: {f.session_id, fragment("lower(coalesce(max(?), max(?)))", f.otel_person, f.person)}
    )
    |> Repo.all()
    |> Enum.reject(&is_nil(elem(&1, 1)))
    |> Map.new()
  end

  # For each fingerprint, the person who used it first in the
  # #{@lookback_weeks} weeks before the end of the window, and their
  # configuration right before it as `{session_id, fingerprint}`, or nil
  # when it was their first. One query reads the session starts of these
  # people in order.
  defp switches(_filters, []), do: %{}

  defp switches(filters, people) do
    since =
      Enum.min(
        [filters.since, DateTime.add(filters.until, -@lookback_weeks * 7 * 86_400)],
        DateTime
      )

    Repo.query!(
      """
      WITH c AS MATERIALIZED (
        SELECT session_id, time, data->>'fingerprint' AS fingerprint FROM events
        WHERE kind = 'session_config' AND time >= $1 AND time < $2
      ), f AS (#{SessionFacts.merged_sql("SELECT session_id FROM c")}),
      p AS (
        SELECT lower(coalesce(f.otel_person, f.person)) AS person, c.* FROM c JOIN f USING (session_id)
      ), o AS (
        SELECT person, time, fingerprint,
          lag(session_id) OVER w AS prev_session, lag(fingerprint) OVER w AS prev_fingerprint
        FROM p WHERE person = ANY($3)
        WINDOW w AS (PARTITION BY person ORDER BY time, session_id)
      )
      SELECT DISTINCT ON (fingerprint) fingerprint, person, prev_session, prev_fingerprint FROM o
      WHERE prev_fingerprint IS DISTINCT FROM fingerprint
      ORDER BY fingerprint, time
      """,
      [since, filters.until, people]
    ).rows
    |> Map.new(fn [fp, person, prev_session, prev_fp] ->
      {fp, %{person: person, previous: prev_session && {prev_session, prev_fp}}}
    end)
  end

  defp previous_ids(switches),
    do: for({_fp, %{previous: {id, _}}} <- switches, uniq: true, do: id)

  @doc """
  The configuration of each session start of the sessions `ids`, by
  `{session_id, fingerprint}`: `parts`, `mcp_servers` and `plugins` (the
  names) and `skills` (the names in the latest skill list of the session),
  each nil when the client sent no list.
  """
  def snapshots(ids) do
    ids = Enum.uniq(ids)

    skills =
      Repo.query!(
        """
        SELECT DISTINCT ON (session_id) session_id,
          ARRAY(SELECT s->>'name' FROM jsonb_array_elements(skills) s ORDER BY 1)
        FROM session_skills WHERE session_id = ANY($1) ORDER BY session_id, time DESC
        """,
        [ids]
      ).rows
      |> Map.new(fn [id, names] -> {id, names} end)

    names = fn
      nil -> nil
      list -> list |> Enum.map(&(&1["name"] || &1)) |> Enum.uniq() |> Enum.sort()
    end

    from(e in Event,
      where: e.kind == "session_config",
      select: %{
        session_id: e.session_id,
        fingerprint: fragment("?->>'fingerprint'", e.data),
        parts: fragment("?->'parts'", e.data),
        mcp_servers: fragment("?->'mcp_servers'", e.data),
        plugins: fragment("?->'plugins'", e.data)
      }
    )
    |> of_sessions(ids)
    |> Repo.all()
    |> Map.new(fn r ->
      {{r.session_id, r.fingerprint},
       %{
         parts: r.parts,
         skills: skills[r.session_id],
         mcp_servers: names.(r.mcp_servers),
         plugins: names.(r.plugins)
       }}
    end)
  end

  @doc """
  The fingerprints of each session in the filters, as a map from the
  session to its distinct fingerprints. A resumed session can have more
  than one.
  """
  def fingerprints(filters) do
    filters
    |> rows()
    |> Enum.group_by(& &1.session_id, & &1.fingerprint)
    |> Map.new(fn {id, fps} -> {id, Enum.uniq(fps)} end)
  end

  # The numbers of a set of sessions: each session and each pull request
  # counts once.
  defp numbers(ids, %{costs: costs, merged: merged}) do
    ids = Enum.uniq(ids)
    prs = ids |> Enum.flat_map(&Map.get(merged, &1, [])) |> Enum.uniq_by(& &1.url)
    spend = ids |> Enum.map(&costs[&1]) |> Enum.reject(&is_nil/1)
    checked = Enum.filter(prs, &(&1.surviving_lines && &1.additions && &1.additions > 0))

    %{
      sessions: length(ids),
      merged: length(prs),
      spend_per_session: if(spend != [], do: Enum.sum(spend) / length(spend)),
      spend_per_change: if(spend != [] and prs != [], do: Enum.sum(spend) / length(prs)),
      survival:
        if(checked != [],
          do: Enum.sum_by(checked, & &1.surviving_lines) / Enum.sum_by(checked, & &1.additions)
        )
    }
  end

  @doc "The sessions of the group of `fingerprint` in `configs/1`."
  def session_ids(filters, fingerprint) do
    for r <- rows(filters), r.fingerprint == fingerprint, uniq: true, do: r.session_id
  end

  @doc "The sessions of the named group `name`."
  def group_session_ids(filters, name) do
    case Repo.get_by(Group, name: name) do
      nil -> []
      g -> for r <- rows(filters), r.fingerprint in g.fingerprints, uniq: true, do: r.session_id
    end
  end

  ## Named groups

  def list_groups, do: Repo.all(from g in Group, order_by: g.name)

  def change_group(attrs \\ %{}), do: Group.changeset(%Group{}, attrs)

  def create_group(attrs), do: %Group{} |> Group.changeset(attrs) |> Repo.insert()

  def delete_group(id) do
    case Repo.get(Group, id) do
      nil -> {:error, :not_found}
      g -> Repo.delete(g)
    end
  end

  defp rows(filters) do
    from(e in Event,
      where: e.kind == "session_config",
      select: %{
        session_id: e.session_id,
        fingerprint: fragment("?->>'fingerprint'", e.data),
        parts: fragment("?->'parts'", e.data),
        rules: fragment("?->'rules'", e.data),
        repo: fragment("?->>'repo'", e.data),
        time: e.time
      }
    )
    |> scope(Map.delete(filters, :person))
    |> person_sessions(filters)
    |> Repo.all()
  end

  defp merged_by_session(ids) do
    from(e in Event,
      join: p in PullRequest,
      on: p.url == fragment("?->>'url'", e.data),
      where: e.kind == "pull_request" and p.state == "merged",
      select: {e.session_id, p}
    )
    |> of_sessions(ids)
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end
end
